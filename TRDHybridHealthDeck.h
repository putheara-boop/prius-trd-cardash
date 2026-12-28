#import <UIKit/UIKit.h>
#import "TRDOBDClient.h"

@protocol TRDHybridHealthDeckDelegate <NSObject>
- (void)hybridDeckSendTelegramReport;
- (void)hybridDeckSetFanLevel:(NSInteger)level;
- (void)hybridDeckDidDismiss;
@end

@interface TRDHVBlockChartView : UIView
@property (nonatomic, copy) NSArray<NSNumber *> *voltages;
@property (nonatomic, assign) BOOL isLive;
@end

@implementation TRDHVBlockChartView
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
    }
    return self;
}

- (void)drawRect:(CGRect)rect {
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGFloat W = rect.size.width, H = rect.size.height;
    CGFloat padL = 42.0, padR = 14.0, padT = 24.0, padB = 28.0;
    CGFloat plotW = W - padL - padR;
    CGFloat plotH = H - padT - padB;
    if (plotW <= 20 || plotH <= 20) return;

    double minV = 13.5, maxV = 17.5;
    // Reference grid lines
    NSDictionary *gridAttr = @{
        NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:10.0 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.38]
    };
    for (double gv = 14.0; gv <= 17.0; gv += 1.0) {
        CGFloat y = padT + plotH * (1.0 - (gv - minV) / (maxV - minV));
        CGContextSetStrokeColorWithColor(c, [UIColor colorWithWhite:1.0 alpha:0.08].CGColor);
        CGContextSetLineWidth(c, 0.8);
        CGContextMoveToPoint(c, padL, y);
        CGContextAddLineToPoint(c, W - padR, y);
        CGContextStrokePath(c);
        NSString *lbl = [NSString stringWithFormat:@"%.1fV", gv];
        [lbl drawAtPoint:CGPointMake(4, y - 6) withAttributes:gridAttr];
    }

    NSArray<NSNumber *> *vals = self.voltages;
    BOOL live = (self.isLive && vals.count >= 14);
    double avg = 15.6;
    if (live) {
        double sum = 0;
        for (int i = 0; i < 14; i++) sum += [vals[i] doubleValue];
        avg = sum / 14.0;
    }

    // Dashed Average Line
    CGFloat avgY = padT + plotH * (1.0 - MAX(0.0, MIN(1.0, (avg - minV) / (maxV - minV))));
    CGContextSaveGState(c);
    CGFloat dash[] = {5.0, 4.0};
    CGContextSetLineDash(c, 0, dash, 2);
    CGContextSetStrokeColorWithColor(c, [UIColor colorWithRed:0.20 green:0.88 blue:1.0 alpha:(live ? 0.55 : 0.20)].CGColor);
    CGContextSetLineWidth(c, 1.0);
    CGContextMoveToPoint(c, padL, avgY);
    CGContextAddLineToPoint(c, W - padR, avgY);
    CGContextStrokePath(c);
    CGContextRestoreGState(c);

    // 14 Bars
    CGFloat gap = 8.0;
    CGFloat bw = (plotW - gap * 13.0) / 14.0;
    NSDictionary *bLblAttr = @{
        NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:10.0 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.60]
    };
    for (int i = 0; i < 14; i++) {
        double v = live ? [vals[i] doubleValue] : (15.55 + ((i % 3) - 1) * 0.04);
        double norm = MAX(0.05, MIN(1.0, (v - minV) / (maxV - minV)));
        CGFloat bh = plotH * norm;
        CGFloat bx = padL + i * (bw + gap);
        CGFloat by = padT + plotH - bh;

        double diff = fabs(v - avg);
        UIColor *barCol;
        if (!live) {
            barCol = [UIColor colorWithWhite:1.0 alpha:0.14];
        } else if (diff >= 0.30) {
            barCol = [UIColor colorWithRed:1.0 green:0.28 blue:0.36 alpha:0.95];
        } else if (diff >= 0.16) {
            barCol = [UIColor colorWithRed:1.0 green:0.74 blue:0.20 alpha:0.95];
        } else {
            barCol = [UIColor colorWithRed:0.16 green:0.90 blue:0.62 alpha:0.92];
        }

        UIBezierPath *bp = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(bx, by, bw, bh) byRoundingCorners:(UIRectCornerTopLeft | UIRectCornerTopRight) cornerRadii:CGSizeMake(5.0, 5.0)];
        CGContextSetFillColorWithColor(c, barCol.CGColor);
        [bp fill];

        // Voltage label above bar
        if (live) {
            NSString *vs = [NSString stringWithFormat:@"%.2f", v];
            NSDictionary *vAttr = @{
                NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:9.5 weight:UIFontWeightBold],
                NSForegroundColorAttributeName: (diff >= 0.16 ? barCol : [UIColor colorWithWhite:0.95 alpha:0.95])
            };
            CGSize sz = [vs sizeWithAttributes:vAttr];
            [vs drawAtPoint:CGPointMake(bx + (bw - sz.width) * 0.5, MAX(2.0, by - 14.0)) withAttributes:vAttr];
        }

        // Block index B01..B14 below
        NSString *bs = [NSString stringWithFormat:@"B%02d", i + 1];
        CGSize bsz = [bs sizeWithAttributes:bLblAttr];
        [bs drawAtPoint:CGPointMake(bx + (bw - bsz.width) * 0.5, padT + plotH + 7.0) withAttributes:bLblAttr];
    }

    if (!live) {
        NSString *msg = @"STANDBY  •  CONNECT vLinker MC+ IN PRIUS FOR LIVE 14-BLOCK TELEMETRY";
        NSDictionary *mAttr = @{
            NSFontAttributeName: [UIFont systemFontOfSize:12.5 weight:UIFontWeightHeavy],
            NSForegroundColorAttributeName: [UIColor colorWithRed:1.0 green:0.80 blue:0.28 alpha:0.92]
        };
        CGSize msz = [msg sizeWithAttributes:mAttr];
        CGRect pill = CGRectMake(padL + (plotW - msz.width - 28) * 0.5, padT + plotH * 0.42, msz.width + 28, 34);
        UIBezierPath *pp = [UIBezierPath bezierPathWithRoundedRect:pill cornerRadius:12.0];
        CGContextSetFillColorWithColor(c, [UIColor colorWithRed:0.05 green:0.07 blue:0.11 alpha:0.92].CGColor);
        [pp fill];
        CGContextSetStrokeColorWithColor(c, [UIColor colorWithRed:1.0 green:0.78 blue:0.25 alpha:0.55].CGColor);
        CGContextSetLineWidth(c, 1.0);
        [pp stroke];
        [msg drawAtPoint:CGPointMake(pill.origin.x + 14, pill.origin.y + 9) withAttributes:mAttr];
    }
}
@end

@interface TRDHybridHealthDeckView : UIView
@property (nonatomic, weak) id<TRDHybridHealthDeckDelegate> delegate;
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UILabel *statusBadge;
@property (nonatomic, strong) NSArray<UILabel *> *kpiValues;
@property (nonatomic, strong) NSArray<UILabel *> *kpiSubs;
@property (nonatomic, strong) TRDHVBlockChartView *chartView;
@property (nonatomic, strong) NSArray<UIButton *> *fanButtons;
@property (nonatomic, strong) NSTimer *refreshTimer;
- (void)presentInView:(UIView *)hostView;
- (void)refreshMetrics;
- (void)dismiss;
@end

@implementation TRDHybridHealthDeckView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.74];

        UIView *bgTap = [[UIView alloc] initWithFrame:self.bounds];
        bgTap.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [bgTap addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismiss)]];
        [self addSubview:bgTap];

        CGFloat W = frame.size.width, H = frame.size.height;
        CGFloat cw = MIN(956.0, W - 40.0), ch = MIN(610.0, H - 64.0);
        self.card = [[UIView alloc] initWithFrame:CGRectMake((W - cw) * 0.5, (H - ch) * 0.5, cw, ch)];
        self.card.backgroundColor = [UIColor colorWithRed:0.045 green:0.060 blue:0.090 alpha:0.97];
        self.card.layer.cornerRadius = 26.0;
        self.card.layer.borderWidth = 1.0;
        self.card.layer.borderColor = [UIColor colorWithRed:0.18 green:0.88 blue:0.65 alpha:0.42].CGColor;
        self.card.clipsToBounds = YES;
        [self addSubview:self.card];

        // Top Specular Rim
        UIView *topRim = [[UIView alloc] initWithFrame:CGRectMake(24, 0, cw - 48, 1.0)];
        topRim.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.22];
        [self.card addSubview:topRim];

        // Header
        UILabel *hdr = [[UILabel alloc] initWithFrame:CGRectMake(28, 18, 460, 24)];
        hdr.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightHeavy];
        hdr.textColor = [UIColor whiteColor];
        hdr.attributedText = [[NSAttributedString alloc] initWithString:@"HYBRID 14-BLOCK DIAGNOSTICS  •  PRIUS ZVW30" attributes:@{NSKernAttributeName: @(1.8)}];
        [self.card addSubview:hdr];

        self.statusBadge = [[UILabel alloc] initWithFrame:CGRectMake(cw - 210, 16, 142, 28)];
        self.statusBadge.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightHeavy];
        self.statusBadge.textAlignment = NSTextAlignmentCenter;
        self.statusBadge.layer.cornerRadius = 9.0;
        self.statusBadge.layer.borderWidth = 0.9;
        self.statusBadge.clipsToBounds = YES;
        [self.card addSubview:self.statusBadge];

        UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        closeBtn.frame = CGRectMake(cw - 56, 12, 36, 36);
        closeBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
        closeBtn.layer.cornerRadius = 18.0;
        closeBtn.layer.borderWidth = 0.85;
        closeBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
        [closeBtn setTitle:@"✕" forState:UIControlStateNormal];
        [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
        [closeBtn addTarget:self action:@selector(dismiss) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:closeBtn];

        UIView *hdrLine = [[UIView alloc] initWithFrame:CGRectMake(24, 56, cw - 48, 0.8)];
        hdrLine.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
        [self.card addSubview:hdrLine];

        // 5 KPI Metric Pods
        NSArray *kTitles = @[@"HV PACK", @"DELTA V", @"HV TEMP", @"INVERTER", @"12V AUX"];
        NSMutableArray *vals = [NSMutableArray array];
        NSMutableArray *subs = [NSMutableArray array];
        CGFloat kGap = 10.0;
        CGFloat kW = (cw - 48.0 - kGap * 4.0) / 5.0;
        for (int i = 0; i < 5; i++) {
            UIView *pod = [[UIView alloc] initWithFrame:CGRectMake(24 + i * (kW + kGap), 68, kW, 86)];
            pod.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.055];
            pod.layer.cornerRadius = 14.0;
            pod.layer.borderWidth = 0.85;
            pod.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.11].CGColor;
            [self.card addSubview:pod];

            UILabel *tl = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, kW - 24, 14)];
            tl.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold];
            tl.textColor = [UIColor colorWithWhite:1.0 alpha:0.52];
            tl.attributedText = [[NSAttributedString alloc] initWithString:kTitles[i] attributes:@{NSKernAttributeName: @(1.3)}];
            [pod addSubview:tl];

            UILabel *vl = [[UILabel alloc] initWithFrame:CGRectMake(12, 26, kW - 24, 30)];
            vl.font = [UIFont monospacedDigitSystemFontOfSize:22.0 weight:UIFontWeightHeavy];
            vl.textColor = [UIColor whiteColor];
            vl.adjustsFontSizeToFitWidth = YES;
            vl.minimumScaleFactor = 0.72;
            vl.text = @"--";
            [pod addSubview:vl];
            [vals addObject:vl];

            UILabel *sl = [[UILabel alloc] initWithFrame:CGRectMake(12, 58, kW - 24, 18)];
            sl.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
            sl.textColor = [UIColor colorWithWhite:1.0 alpha:0.64];
            sl.adjustsFontSizeToFitWidth = YES;
            sl.minimumScaleFactor = 0.75;
            sl.text = @"--";
            [pod addSubview:sl];
            [subs addObject:sl];
        }
        self.kpiValues = vals;
        self.kpiSubs = subs;

        // 14-Block Voltage Bar Chart Container
        UIView *chartCard = [[UIView alloc] initWithFrame:CGRectMake(24, 168, cw - 48, ch - 252)];
        chartCard.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.04];
        chartCard.layer.cornerRadius = 18.0;
        chartCard.layer.borderWidth = 0.85;
        chartCard.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
        [self.card addSubview:chartCard];

        UILabel *cHdr = [[UILabel alloc] initWithFrame:CGRectMake(16, 10, 380, 16)];
        cHdr.font = [UIFont systemFontOfSize:10.0 weight:UIFontWeightBold];
        cHdr.textColor = [UIColor colorWithWhite:1.0 alpha:0.52];
        cHdr.attributedText = [[NSAttributedString alloc] initWithString:@"14-BLOCK MODULE VOLTAGE BALANCE (V)" attributes:@{NSKernAttributeName: @(1.4)}];
        [chartCard addSubview:cHdr];

        self.chartView = [[TRDHVBlockChartView alloc] initWithFrame:CGRectMake(8, 28, chartCard.bounds.size.width - 16, chartCard.bounds.size.height - 34)];
        [chartCard addSubview:self.chartView];

        // Bottom Controls: HV Fan Boost + Telegram Report
        CGFloat botY = ch - 68.0;
        UILabel *fanLbl = [[UILabel alloc] initWithFrame:CGRectMake(28, botY + 12, 118, 22)];
        fanLbl.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightHeavy];
        fanLbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.65];
        fanLbl.text = @"HV FAN BOOST:";
        [self.card addSubview:fanLbl];

        NSArray *fTitles = @[@"AUTO", @"LVL 2", @"LVL 4", @"MAX 6"];
        NSInteger fVals[4] = {0, 2, 4, 6};
        NSMutableArray *fbs = [NSMutableArray array];
        for (int i = 0; i < 4; i++) {
            UIButton *fb = [UIButton buttonWithType:UIButtonTypeCustom];
            fb.frame = CGRectMake(148 + i * 96, botY + 4, 88, 38);
            fb.tag = fVals[i];
            fb.layer.cornerRadius = 11.0;
            fb.layer.borderWidth = 0.9;
            fb.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightHeavy];
            [fb setTitle:fTitles[i] forState:UIControlStateNormal];
            [fb addTarget:self action:@selector(fanBtnTapped:) forControlEvents:UIControlEventTouchUpInside];
            [self.card addSubview:fb];
            [fbs addObject:fb];
        }
        self.fanButtons = fbs;

        UIButton *tgBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        tgBtn.frame = CGRectMake(cw - 240, botY + 4, 216, 38);
        tgBtn.layer.cornerRadius = 11.0;
        tgBtn.layer.borderWidth = 1.0;
        tgBtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.62 blue:0.96 alpha:0.24];
        tgBtn.layer.borderColor = [UIColor colorWithRed:0.25 green:0.80 blue:1.0 alpha:0.75].CGColor;
        [tgBtn setTitle:@"SEND REPORT TO TELEGRAM" forState:UIControlStateNormal];
        [tgBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        tgBtn.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightHeavy];
        [tgBtn addTarget:self action:@selector(tgTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:tgBtn];
    }
    return self;
}

- (void)presentInView:(UIView *)hostView {
    [self refreshMetrics];
    self.alpha = 0.0;
    self.card.transform = CGAffineTransformMakeTranslation(0, 36.0);
    self.layer.zPosition = 99996.0;
    [hostView addSubview:self];
    [hostView bringSubviewToFront:self];
    [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.86 initialSpringVelocity:0.35 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        self.alpha = 1.0;
        self.card.transform = CGAffineTransformIdentity;
    } completion:nil];
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(refreshMetrics) userInfo:nil repeats:YES];
}

- (void)refreshMetrics {
    TRDOBDClient *obd = [TRDOBDClient sharedClient];
    BOOL live = (obd.isConnected && obd.hvPackVoltage > 50.0);
    if (live) {
        self.statusBadge.text = @"OBD2 LIVE";
        self.statusBadge.textColor = [UIColor colorWithRed:0.22 green:0.96 blue:0.62 alpha:1.0];
        self.statusBadge.backgroundColor = [UIColor colorWithRed:0.10 green:0.45 blue:0.28 alpha:0.32];
        self.statusBadge.layer.borderColor = [UIColor colorWithRed:0.22 green:0.96 blue:0.62 alpha:0.65].CGColor;
    } else {
        self.statusBadge.text = @"OBD STANDBY";
        self.statusBadge.textColor = [UIColor colorWithRed:1.0 green:0.78 blue:0.28 alpha:1.0];
        self.statusBadge.backgroundColor = [UIColor colorWithRed:0.45 green:0.32 blue:0.08 alpha:0.32];
        self.statusBadge.layer.borderColor = [UIColor colorWithRed:1.0 green:0.78 blue:0.28 alpha:0.55].CGColor;
    }

    double dv = (obd.hvBlockMaxV > 5.0) ? MAX(0.0, obd.hvBlockMaxV - obd.hvBlockMinV) : 0.0;
    self.kpiValues[0].text = live ? [NSString stringWithFormat:@"%.1f V", obd.hvPackVoltage] : @"--.- V";
    self.kpiSubs[0].text = live ? [NSString stringWithFormat:@"%+.1f A  •  SOC %.0f%%", obd.hvPackCurrent, obd.hybridBatterySOC] : @"Not connected";

    self.kpiValues[1].text = (live && obd.hvBlockMaxV > 5.0) ? [NSString stringWithFormat:@"%.2f V", dv] : @"--.-- V";
    if (!live) {
        self.kpiValues[1].textColor = [UIColor whiteColor];
        self.kpiSubs[1].text = @"Target < 0.20 V";
    } else if (dv >= 0.35) {
        self.kpiValues[1].textColor = [UIColor colorWithRed:1.0 green:0.30 blue:0.38 alpha:1.0];
        self.kpiSubs[1].text = @"CHECK WEAK BLOCK";
    } else if (dv >= 0.20) {
        self.kpiValues[1].textColor = [UIColor colorWithRed:1.0 green:0.76 blue:0.22 alpha:1.0];
        self.kpiSubs[1].text = @"FAIR BALANCE";
    } else {
        self.kpiValues[1].textColor = [UIColor colorWithRed:0.20 green:0.95 blue:0.62 alpha:1.0];
        self.kpiSubs[1].text = @"HEALTHY PACK";
    }

    self.kpiValues[2].text = (live && obd.hvBatteryTempC > 0.5) ? [NSString stringWithFormat:@"%.1f°C", obd.hvBatteryTempC] : @"--°C";
    self.kpiSubs[2].text = (live && obd.hvIntakeTempC > 0.5) ? [NSString stringWithFormat:@"Intake %.1f°C", obd.hvIntakeTempC] : @"HV Thermal";

    self.kpiValues[3].text = (live && obd.inverterTempC > 0.5) ? [NSString stringWithFormat:@"%.0f°C", obd.inverterTempC] : @"--°C";
    if (live && obd.hasLiveFuelTrim) {
        self.kpiSubs[3].text = [NSString stringWithFormat:@"ECT %.0f°C • LTFT %+.1f%%", obd.coolantTempC, obd.longTermFuelTrimPct];
    } else {
        self.kpiSubs[3].text = (live && obd.coolantTempC > 0.5) ? [NSString stringWithFormat:@"Engine %.0f°C", obd.coolantTempC] : @"Inverter / ECT";
    }

    self.kpiValues[4].text = (live && obd.auxBatteryVoltage > 5.0) ? [NSString stringWithFormat:@"%.2f V", obd.auxBatteryVoltage] : @"--.- V";
    self.kpiSubs[4].text = (live && obd.auxBatteryVoltage >= 13.4) ? @"DC-DC CHARGING" : @"12V Aux System";

    self.chartView.voltages = obd.hvBlockVoltages;
    self.chartView.isLive = live;
    [self.chartView setNeedsDisplay];

    NSInteger curFan = [obd respondsToSelector:@selector(manualHVFanSpeed)] ? [[obd valueForKey:@"manualHVFanSpeed"] integerValue] : 0;
    for (UIButton *fb in self.fanButtons) {
        BOOL sel = (fb.tag == curFan);
        fb.backgroundColor = sel ? [UIColor colorWithRed:0.16 green:0.86 blue:0.62 alpha:0.28] : [UIColor colorWithWhite:1.0 alpha:0.06];
        fb.layer.borderColor = (sel ? [UIColor colorWithRed:0.22 green:0.96 blue:0.66 alpha:0.85] : [UIColor colorWithWhite:1.0 alpha:0.14]).CGColor;
        [fb setTitleColor:(sel ? [UIColor whiteColor] : [UIColor colorWithWhite:1.0 alpha:0.68]) forState:UIControlStateNormal];
    }
}

- (void)fanBtnTapped:(UIButton *)sender {
    if ([self.delegate respondsToSelector:@selector(hybridDeckSetFanLevel:)]) {
        [self.delegate hybridDeckSetFanLevel:sender.tag];
    }
    [self refreshMetrics];
}

- (void)tgTapped {
    if ([self.delegate respondsToSelector:@selector(hybridDeckSendTelegramReport)]) {
        [self.delegate hybridDeckSendTelegramReport];
    }
}

- (void)dismiss {
    [self.refreshTimer invalidate];
    self.refreshTimer = nil;
    [UIView animateWithDuration:0.22 animations:^{
        self.alpha = 0.0;
        self.card.transform = CGAffineTransformMakeTranslation(0, 28.0);
    } completion:^(BOOL fin) {
        [self removeFromSuperview];
        if ([self.delegate respondsToSelector:@selector(hybridDeckDidDismiss)]) {
            [self.delegate hybridDeckDidDismiss];
        }
    }];
}

@end
