#import "TRDWelcomeGate.h"
-(TRDSettingsMenu *)settingsMenu:(NSString *)title message:(NSString *)message{TRDSettingsMenu *m=[TRDSettingsMenu alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleActionSheet];return m;}
-(void)presentSettingsMenu:(TRDSettingsMenu *)m{[self.settingsSheet dismiss];self.settingsSheet=m;m.openedAt=[NSDate timeIntervalSinceReferenceDate];m.frame=self.view.bounds;__weak Dashboard *weak=self;m.miniPlayer=self.miniPlayer;self.miniPlayer.hidden=NO;[m.panel addSubview:self.miniPlayer];[m.panel bringSubviewToFront:m.closeButton];m.onDismiss=^{Dashboard *v=weak;v.settingsSheet=nil;v.miniPlayer.hidden=YES;[v.view addSubview:v.miniPlayer];[v.view setNeedsLayout];};m.layer.zPosition=99990.0;[self.view addSubview:m];[self.view bringSubviewToFront:m];[self refreshMini];[m setNeedsLayout];[m layoutIfNeeded];}
-(void)confirmSettingsActionTitle:(NSString *)title message:(NSString *)message confirmTitle:(NSString *)confirmTitle onConfirm:(void(^)(void))onConfirm{
 TRDSettingsMenu *confirm=[self settingsMenu:title?:@"CONFIRM ACTION" message:message?:@"Please confirm to continue."];
 [confirm addAction:[TRDSettingAction actionWithTitle:confirmTitle?:@"Confirm" style:0 handler:^(TRDSettingAction *a){if(onConfirm)onConfirm();}]];
 [confirm addAction:[TRDSettingAction actionWithTitle:@"↩️ Back to CAR SETTINGS (ยกเลิก)" style:0 handler:^(TRDSettingAction *a){[self carSettings];}]];
 [self presentSettingsMenu:confirm];
}
-(void)carSettings{NSArray *modes=@[@"Auto: day 06:00-18:00",@"Day: manual",@"Night: manual"];NSInteger safeMode=MAX(0,MIN(2,self.displayMode));TRDSettingsMenu *m=[self settingsMenu:@"CAR SETTINGS" message:modes[safeMode]];BOOL gestOff=[[NSUserDefaults standardUserDefaults] boolForKey:@"TRDFrontGestureDisabled"];[m addAction:[TRDSettingAction actionWithTitle:gestOff?@"✋ เซนเซอร์มือกล้องหน้า (ฝั่งคนขับ): OFF (แตะเปิด)":@"✋ เซนเซอร์มือกล้องหน้า (ฝั่งคนขับ): ON (แตะปิด)" style:0 handler:^(TRDSettingAction *a){NSUserDefaults *ug=[NSUserDefaults standardUserDefaults];BOOL nextOff=![ug boolForKey:@"TRDFrontGestureDisabled"];[ug setBool:nextOff forKey:@"TRDFrontGestureDisabled"];[ug synchronize];if(nextOff){[[TRDFrontGestureEngine sharedEngine] stop];[self showGestureToast:@"✋ ปิดเซนเซอร์กล้องหน้าแล้ว"];}else{[[TRDFrontGestureEngine sharedEngine] startIfEnabled];[self showGestureToast:@"✋ เปิดเซนเซอร์มือฝั่งคนขับแล้ว"];}[self carSettings];}]];NSInteger voiceLang=[[NSUserDefaults standardUserDefaults] integerForKey:@"TRDVoiceLanguage"];NSString *voiceTitle=voiceLang==1?@"Greeting voice: ภาษาไทย":(voiceLang==2?@"Greeting voice: Muted (Off)":@"Greeting voice: English (US)");[m addAction:[TRDSettingAction actionWithTitle:voiceTitle style:0 handler:^(TRDSettingAction *a){[self voiceLanguageSettings];}]];[m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"⛽ Fuel (%@): %.2f ฿/L",TRDFuelShortCode([TRDOBDClient sharedClient].selectedFuelTypeIndex),[TRDOBDClient sharedClient].fuelPricePerLiter] style:0 handler:^(TRDSettingAction *a){[self openFuelPriceSettings];}]];[m addAction:[TRDSettingAction actionWithTitle:@"🛡️ Brake & ABS Diagnostics" style:0 handler:^(TRDSettingAction *a){[self openBrakeDiagnosticsMenu];}]];[m addAction:[TRDSettingAction actionWithTitle:@"🔋 Hybrid, Auto Fan & Transaxle Health" style:0 handler:^(TRDSettingAction *a){[self openHybridDiagnosticsMenu];}]];[m addAction:[TRDSettingAction actionWithTitle:@"🔍 สแกน / วิเคราะห์โค้ดไฟโชว์ (OBD2 DTC ไทย)" style:0 handler:^(TRDSettingAction *a){[self openDTCScannerMenu];}]];[m addAction:[TRDSettingAction actionWithTitle:@"🔕 ตั้งเสียงถอยเรือนไมล์ (ติ๊ดเดียว / ต่อเนื่อง)" style:0 handler:^(TRDSettingAction *a){[self openReverseBeepMenu];}]];BOOL pBeltOff=[[NSUserDefaults standardUserDefaults] boolForKey:@"TRDPassengerBeltBeepOff"];[m addAction:[TRDSettingAction actionWithTitle:pBeltOff?@"🔕 เสียงเตือนเข็มขัดเบาะข้าง (7C0): ปิดอยู่ (แตะเปิด)":@"🔔 เสียงเตือนเข็มขัดเบาะข้าง (7C0): เปิดปกติ (แตะปิด)" style:0 handler:^(TRDSettingAction *a){BOOL sent=[[TRDOBDClient sharedClient] setPriusPassengerSeatbeltBeepOff:!pBeltOff];[self showVoiceToast:(!pBeltOff?(sent?@"🔕 ปิดเสียงเตือนเข็มขัดเบาะข้างในเรือนไมล์แล้ว (คนขับยังเปิดปกติ)":@"🔕 บันทึกปิดเสียงเบาะข้างแล้ว (ส่งเข้าเรือนไมล์เมื่อต่อ OBD2)"):@"🔔 เปิดเสียงเตือนเข็มขัดเบาะข้างกลับเป็นค่าโรงงานแล้ว") color:[UIColor colorWithRed:0.25 green:0.95 blue:0.65 alpha:1.0] autoHide:3.0];[self carSettings];}]];[m addAction:[TRDSettingAction actionWithTitle:@"📱 เชื่อมต่อมือถือ / ส่ง Google Maps ขึ้นจอรถ" style:0 handler:^(TRDSettingAction *a){[self openMobileCompanionMenu];}]];[m addAction:[TRDSettingAction actionWithTitle:@"🚗 Test Reverse Camera & Beep" style:0 handler:^(TRDSettingAction *a){[[TRDOBDClient sharedClient] toggleTestReverseGear];}]];[m addAction:[TRDSettingAction actionWithTitle:@"💡 Test Headlights & Brake Lights (6s)" style:0 handler:^(TRDSettingAction *a){[self runLightShowTest];}]];
 NSUserDefaults *pSet=[NSUserDefaults standardUserDefaults];
 TRDOBDClient *obdSet=[TRDOBDClient sharedClient];
 double nbVal=[pSet objectForKey:@"TRDNightBrightness"]?[pSet doubleForKey:@"TRDNightBrightness"]:0.08;
 if(nbVal<0.04 || nbVal>0.30) nbVal=0.08;
 [m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"🌙 ความสว่างกลางคืน: %.0f%% (แตะสลับ 5/8/12/18%%)", nbVal*100.0] style:0 handler:^(TRDSettingAction *a){
  double cur=[pSet objectForKey:@"TRDNightBrightness"]?[pSet doubleForKey:@"TRDNightBrightness"]:0.08;
  double nxt=(cur<0.065)?0.08:((cur<0.10)?0.12:((cur<0.15)?0.18:0.05));
  [pSet setDouble:nxt forKey:@"TRDNightBrightness"];
  [pSet synchronize];
  if(self.nightMode)[UIScreen mainScreen].brightness=(CGFloat)nxt;
  [self showGestureToast:[NSString stringWithFormat:@"🌙 ตั้งความสว่างกลางคืน %.0f%% แล้ว", nxt*100.0]];
  [self carSettings];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🔄 รีเฟรชปุ่มพวงมาลัย Bluetooth (1-Tap AVRCP Reset)" style:0 handler:^(TRDSettingAction *a){
  trd_run_bg("/usr/bin/killall BTAvrcp 2>/dev/null");
  [self showGestureToast:@"🔄 รีเฟรชปุ่มพวงมาลัย Bluetooth เรียบร้อยครับ"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"📶 บังคับจับฮอตสปอต PeePuT ทันที" style:0 handler:^(TRDSettingAction *a){
  notify_post("com.codex.trd.network.internet.force");
  [self showGestureToast:@"📶 กำลังสลับไปจับฮอตสปอต PeePuT..."];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:obdSet.autoDoorLockEnabled?@"🔒 Auto Door Lock (≥20 km/h): ON":@"🔓 Auto Door Lock (≥20 km/h): OFF" style:0 handler:^(TRDSettingAction *a){
  [obdSet setAutoDoorLockEnabled:!obdSet.autoDoorLockEnabled];
  [self carSettings];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:obdSet.autoDoorUnlockOnParkEnabled?@"🔑 Auto Unlock in Park (P): ON":@"🔑 Auto Unlock in Park (P): OFF" style:0 handler:^(TRDSettingAction *a){
  [obdSet setAutoDoorUnlockOnParkEnabled:!obdSet.autoDoorUnlockOnParkEnabled];
  [self carSettings];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🚘 ทดสอบล็อก / ปลดล็อกประตูผ่าน OBD (750)" style:0 handler:^(TRDSettingAction *a){
  TRDSettingsMenu *dm=[self settingsMenu:@"🚘 BODY ECU DOOR LOCK TEST (0x750)" message:@"สั่งล็อก/ปลดล็อกประตูผ่าน vLinker MC+ ไปยัง Toyota Body ECU (อาจขึ้นอยู่กับเกียร์และสวิตช์รถ)"];
  [dm addAction:[TRDSettingAction actionWithTitle:@"🔒 Lock All Doors (สั่งล็อกทุกบาน)" style:0 handler:^(TRDSettingAction *x){[obdSet requestDoorLock:YES];}]];
  [dm addAction:[TRDSettingAction actionWithTitle:@"🔓 Unlock All Doors (สั่งปลดล็อก)" style:0 handler:^(TRDSettingAction *x){[obdSet requestDoorLock:NO];}]];
  [dm addAction:[TRDSettingAction actionWithTitle:@"↩️ กลับหน้า CAR SETTINGS" style:0 handler:^(TRDSettingAction *x){[self carSettings];}]];
  [self presentSettingsMenu:dm];
 }]];
 double totalKm=[pSet doubleForKey:@"TRDTotalOdometer"];double lastService=[pSet doubleForKey:@"TRDLastServiceKm"];double interval=[pSet doubleForKey:@"TRDServiceInterval"]?:10000.0;double remaining=interval-(totalKm-lastService);NSString *serviceTitle=[NSString stringWithFormat:@"🔧 Service: %.0f/%.0f km (%@)",totalKm-lastService,interval,remaining<=0?@"DUE NOW":[NSString stringWithFormat:@"%.0f km left",remaining]];[m addAction:[TRDSettingAction actionWithTitle:serviceTitle style:0 handler:^(TRDSettingAction *a){[self serviceSettings];}]];NSString *wTitle=self.currentTemperature>0?[NSString stringWithFormat:@"🌧️ Weather: %.0f°C (%@)",self.currentTemperature,self.rainDetected?@"Rain Alert":@"Clear"]:@"🌧️ Weather & Road";[m addAction:[TRDSettingAction actionWithTitle:wTitle style:0 handler:^(TRDSettingAction *a){[self weatherSettings];}]];
 [m addAction:[TRDSettingAction actionWithTitle:@"⛽ Find Gas Station (ปั๊มน้ำมันใกล้ฉัน)" style:0 handler:^(TRDSettingAction *a){[self confirmSettingsActionTitle:@"CONFIRM NAVIGATION" message:@"Leave CAR SETTINGS to search nearest gas station in Maps? (ค้นหาปั๊มน้ำมันใกล้ฉัน)" confirmTitle:@"✅ Confirm: Find Gas Station (เปิดค้นหาปั๊มน้ำมัน)" onConfirm:^{[self navigateToNearestGasStation];}];}]];
 [m addAction:[TRDSettingAction actionWithTitle:@"☕ Find Rest Area / Coffee (จุดพักรถ)" style:0 handler:^(TRDSettingAction *a){[self confirmSettingsActionTitle:@"CONFIRM NAVIGATION" message:@"Leave CAR SETTINGS to search nearest rest area in Maps? (ค้นหาจุดพักรถใกล้ฉัน)" confirmTitle:@"✅ Confirm: Find Rest Area (เปิดค้นหาจุดพักรถ)" onConfirm:^{[self navigateToNearestRestArea];}];}]];
 BOOL camRadar=[pSet objectForKey:@"TRDSpeedCameraAlerts"]?[pSet boolForKey:@"TRDSpeedCameraAlerts"]:YES;
 [m addAction:[TRDSettingAction actionWithTitle:camRadar?@"📷 Speed Camera Radar: ON":@"📷 Speed Camera Radar: OFF" style:0 handler:^(TRDSettingAction *a){
  [pSet setBool:!camRadar forKey:@"TRDSpeedCameraAlerts"];
  [pSet synchronize];
  [self carSettings];
 }]];
 BOOL batGuard=[pSet objectForKey:@"TRDBatteryHealthGuard"]?[pSet boolForKey:@"TRDBatteryHealthGuard"]:YES;
 [m addAction:[TRDSettingAction actionWithTitle:batGuard?@"🔋 Battery Health Guard (80%): ON":@"🔋 Battery Health Guard (80%): OFF" style:0 handler:^(TRDSettingAction *a){
  [pSet setBool:!batGuard forKey:@"TRDBatteryHealthGuard"];
  [pSet synchronize];
  [self carSettings];
 }]];
 BOOL mapConfirmGuard=[pSet objectForKey:@"TRDMapConfirmGuard"]?[pSet boolForKey:@"TRDMapConfirmGuard"]:NO;
 [m addAction:[TRDSettingAction actionWithTitle:mapConfirmGuard?@"🛡️ Map/CarPlay Ghost-Tap Guard: ON":@"🛡️ Map/CarPlay Ghost-Tap Guard: OFF" style:0 handler:^(TRDSettingAction *a){
  [pSet setBool:!mapConfirmGuard forKey:@"TRDMapConfirmGuard"];
  [pSet synchronize];
  [self carSettings];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"❤️ Speed Dial / ICE Contact" style:0 handler:^(TRDSettingAction *a){[self openSpeedDial];}]];BOOL hotCar=[pSet objectForKey:@"TRDHotCarSaver"]?[pSet boolForKey:@"TRDHotCarSaver"]:YES;[m addAction:[TRDSettingAction actionWithTitle:hotCar?@"☀️ Hot Car Protector: ON":@"☀️ Hot Car Protector: OFF" style:0 handler:^(TRDSettingAction *a){[pSet setBool:!hotCar forKey:@"TRDHotCarSaver"];[pSet synchronize];self.hotCarSaverEnabled=!hotCar;[self carSettings];}]];[m addAction:[TRDSettingAction actionWithTitle:@"Wi-Fi network" style:0 handler:^(TRDSettingAction *a){[self wifiSettings];}]];[m addAction:[TRDSettingAction actionWithTitle:@"Audio output" style:0 handler:^(TRDSettingAction *a){[self audioOutputSettings];}]];[m addAction:[TRDSettingAction actionWithTitle:@"Day / Night" style:0 handler:^(TRDSettingAction *a){[self displaySettings];}]];[m addAction:[TRDSettingAction actionWithTitle:@"Accent theme" style:0 handler:^(TRDSettingAction *a){[self themeSettings];}]];[m addAction:[TRDSettingAction actionWithTitle:@"Sound profiles by app" style:0 handler:^(TRDSettingAction *a){[self soundProfileSettings];}]];[m addAction:[TRDSettingAction actionWithTitle:TRDAutoEnabled()?@"Autoplay on car Bluetooth: ON":@"Autoplay on car Bluetooth: OFF" style:0 handler:^(TRDSettingAction *a){NSFileManager *fm=[NSFileManager defaultManager];NSString *path=TRDAutoFile(@"autoplay-disabled");if([fm fileExistsAtPath:path])[fm removeItemAtPath:path error:nil];else [@"off"writeToFile:path atomically:YES encoding:4 error:nil];[fm removeItemAtPath:TRDAutoFile(@"autoplay.plist") error:nil];[self carSettings];}]];

 [m addAction:[TRDSettingAction actionWithTitle:[TRDAutoSettings()[@"offlineOnly"]boolValue]?@"Autoplay downloaded only: ON":@"Autoplay downloaded only: OFF" style:0 handler:^(TRDSettingAction *a){NSMutableDictionary *cfg=[TRDAutoSettings() mutableCopy]?:[NSMutableDictionary dictionary];cfg[@"offlineOnly"]=@(![cfg[@"offlineOnly"]boolValue]);[cfg writeToFile:TRDAutoFile(@"autoplay-settings.plist") atomically:YES];[self carSettings];}]];[m addAction:[TRDSettingAction actionWithTitle:@"🧹 Clear Cache & Purge RAM (ล้างแคช/คืนแรม)" style:0 handler:^(TRDSettingAction *a){
  [[NSURLCache sharedURLCache] removeAllCachedResponses];
  [self releaseArtwork];
  if(!self.mapMode && !self.carplayMode && self.mapWebView){[self teardownMapWebView];}
  size_t (*relief)(void *, size_t)=(size_t (*)(void *, size_t))dlsym(RTLD_DEFAULT,"malloc_zone_pressure_relief");
  if(relief)relief(NULL,0);
  trd_run_bg("rm -rf /tmp/*.png /var/mobile/Library/Caches/com.codex.cardash/* 2>/dev/null");
  double curRam = TRDCurrentRAMMegabytes();
  NSString *ramMsg = [NSString stringWithFormat:@"ล้างแคช (NSURLCache + WebView + Artwork) และคืนแรมให้ iOS เรียบร้อยแล้วครับ\n• หน่วยความจำ CarDash ปัจจุบัน: %.1f MB", curRam];
  TRDSettingsMenu *done=[self settingsMenu:@"🧹 CACHE CLEARED" message:ramMsg];
  [done addAction:[TRDSettingAction actionWithTitle:@"↩️ กลับหน้า CAR SETTINGS" style:0 handler:^(TRDSettingAction *x){[self carSettings];}]];
  [self presentSettingsMenu:done];
 }]];[m addAction:[TRDSettingAction actionWithTitle:self.calmDrive?@"Wheel animation: OFF":@"Wheel animation: ON" style:0 handler:^(TRDSettingAction *a){[self toggleCalmDrive];[self carSettings];}]];[m addAction:[TRDSettingAction actionWithTitle:@"Screen off - keep audio" style:0 handler:^(TRDSettingAction *a){[self confirmSettingsActionTitle:@"CONFIRM SCREEN OFF" message:@"Turn display off while keeping audio playing? (ปิดหน้าจอชั่วคราว โดยเสียงยังเล่นต่อ)" confirmTitle:@"✅ Confirm: Screen Off (ปิดหน้าจอ)" onConfirm:^{[self screenOff];}];}]];[m addAction:[TRDSettingAction actionWithTitle:@"Preview Welcome" style:0 handler:^(TRDSettingAction *a){[self previewWelcome];}]];[m addAction:[TRDSettingAction actionWithTitle:@"iPad Settings" style:0 handler:^(TRDSettingAction *a){[self confirmSettingsActionTitle:@"EXIT TO IPAD SETTINGS?" message:@"Leave CarDash and open Apple iPad Settings? (ออกจาก CarDash ไปหน้าตั้งค่า iPad)" confirmTitle:@"✅ Confirm: Open iPad Settings (เปิดตั้งค่า iPad)" onConfirm:^{[self send:@"com.apple.Preferences"];}];}]];[m addAction:[TRDSettingAction actionWithTitle:@"📍 Trip A/B/C & GPS (จัดการทริป)" style:0 handler:^(TRDSettingAction *a){[self resetTripMenu];}]];[m addAction:[TRDSettingAction actionWithTitle:@"GPS status / Restart" style:0 handler:^(TRDSettingAction *a){[self gpsSettings];}]];[self presentSettingsMenu:m];}
-(void)serviceSettings{
 NSUserDefaults *p=[NSUserDefaults standardUserDefaults];
 double totalKm=[p doubleForKey:@"TRDTotalOdometer"];
 if(totalKm<=0) totalKm=185240.0;
 double lastService=[p doubleForKey:@"TRDLastServiceKm"];
 if(lastService<=0) { lastService=185000.0; [p setDouble:lastService forKey:@"TRDLastServiceKm"]; }
 double interval=[p doubleForKey:@"TRDServiceInterval"]?:10000.0;
 double distanceDriven=totalKm-lastService;
 if(distanceDriven<0) distanceDriven=0;
 double remaining=interval-distanceDriven;
 NSString *lastDate=[p stringForKey:@"TRDLastOilChangeDate"]?:@"12 พ.ย. 2026";
 NSString *statusAlert=remaining<=0?@"⚠️ ถึงกำหนดเปลี่ยนน้ำมันเครื่องทันที (DUE NOW!)":(remaining<=1000?@"⚠️ ใกล้ถึงกำหนดเปลี่ยน (เหลือน้อยกว่า 1,000 km)":@"✅ สภาพน้ำมันเครื่อง: ปกติดี");
 NSString *msg=[NSString stringWithFormat:@"%@\n\n🛢️ น้ำมันเครื่องสังเคราะห์แท้ 0W-20 (Prius Gen 3)\n📅 เปลี่ยนล่าสุด: %@ ที่ %.1f km\n🎯 กำหนดเปลี่ยนถัดไป: %.1f km\n⏳ ระยะทางที่เหลือ: %.1f km\n🚗 เลขไมล์รวมสะสม (Odo): %.1f km\n⚙️ รอบเปลี่ยนปัจจุบัน: ทุก %.0f km",statusAlert,lastDate,lastService,lastService+interval,remaining,totalKm,interval];
 TRDSettingsMenu *m=[self settingsMenu:@"🛢️ ระบบบันทึกประวัติน้ำมันเครื่อง (OIL SERVICE)" message:msg];
 [m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"➕ บันทึกเปลี่ยนน้ำมันเครื่องวันนี้ (ไมล์ %.0f km)",totalKm] style:0 handler:^(TRDSettingAction *a){
  NSDateFormatter *df=[[NSDateFormatter alloc] init];
  df.locale=[[NSLocale alloc] initWithLocaleIdentifier:@"th_TH"];
  df.dateFormat=@"d MMM yyyy (HH:mm)";
  NSString *nowStr=[df stringFromDate:[NSDate date]];
  [p setDouble:totalKm forKey:@"TRDLastServiceKm"];
  [p setObject:nowStr forKey:@"TRDLastOilChangeDate"];
  NSMutableArray *hist=[[p arrayForKey:@"TRDOilServiceHistory"] mutableCopy]?:[NSMutableArray array];
  NSDictionary *rec=@{@"date":nowStr, @"odo":@(totalKm), @"next":@(totalKm+interval), @"interval":@(interval)};
  [hist insertObject:rec atIndex:0];
  if(hist.count>10)[hist removeLastObject];
  [p setObject:hist forKey:@"TRDOilServiceHistory"];
  [p synchronize];
  [self serviceSettings];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"📋 ดูประวัติการเปลี่ยนน้ำมันเครื่องย้อนหลัง" style:0 handler:^(TRDSettingAction *a){
  [self showOilServiceHistoryMenu];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"⚙️ รอบ 10,000 km (มาตรฐานสังเคราะห์แท้ 0W-20)" style:0 handler:^(TRDSettingAction *a){
  [p setDouble:10000.0 forKey:@"TRDServiceInterval"];
  [p synchronize];
  [self serviceSettings];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"⚙️ รอบ 8,000 km (ถนอมเครื่องยนต์พิเศษ)" style:0 handler:^(TRDSettingAction *a){
  [p setDouble:8000.0 forKey:@"TRDServiceInterval"];
  [p synchronize];
  [self serviceSettings];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"⚙️ รอบ 5,000 km (การใช้งานหนัก / กึ่งสังเคราะห์)" style:0 handler:^(TRDSettingAction *a){
  [p setDouble:5000.0 forKey:@"TRDServiceInterval"];
  [p synchronize];
  [self serviceSettings];
 }]];
 [self presentSettingsMenu:m];
}
-(void)showOilServiceHistoryMenu{
 NSUserDefaults *p=[NSUserDefaults standardUserDefaults];
 NSArray *hist=[p arrayForKey:@"TRDOilServiceHistory"];
 NSMutableString *histMsg=[NSMutableString string];
 if(hist.count==0){
  [histMsg appendString:@"ยังไม่มีบันทึกประวัติย้อนหลังในระบบ\nกด 'บันทึกเปลี่ยนน้ำมันเครื่องวันนี้' เพื่อเริ่มบันทึกครั้งแรกครับ"];
 }else{
  for(NSInteger i=0; i<hist.count; i++){
   NSDictionary *d=hist[i];
   [histMsg appendFormat:@"%ld. วันที่: %@\n    ไมล์: %.0f km  ➔  ครั้งถัดไป: %.0f km\n\n",(long)(i+1), d[@"date"]?:@"-", [d[@"odo"] doubleValue], [d[@"next"] doubleValue]];
  }
 }
 TRDSettingsMenu *m=[self settingsMenu:@"📋 ประวัติการเปลี่ยนถ่ายน้ำมันเครื่อง" message:histMsg];
 [m addAction:[TRDSettingAction actionWithTitle:@"‹ กลับหน้าระบบน้ำมันเครื่อง" style:0 handler:^(TRDSettingAction *a){
  [self serviceSettings];
 }]];
 [self presentSettingsMenu:m];
}
-(void)weatherSettings{
 NSString *rainStr=self.rainDetected?@"Rain / Wet road detected 🌧️":@"No rain / Dry road ☀️";NSString *msg=[NSString stringWithFormat:@"Temperature: %.1f °C\nRain rate: %.2f mm/h\nStatus: %@\nCode: %ld",self.currentTemperature,self.currentRainMm,rainStr,(long)self.currentWeatherCode];TRDSettingsMenu *m=[self settingsMenu:@"WEATHER & ROAD" message:msg];[m addAction:[TRDSettingAction actionWithTitle:@"🔄 Refresh weather now" style:0 handler:^(TRDSettingAction *a){if(self.fix)[self fetchWeatherForCoordinate:self.fix.coordinate];[self carSettings];}]];[self presentSettingsMenu:m];}
-(void)voiceLanguageSettings{TRDSettingsMenu *m=[self settingsMenu:@"GREETING VOICE" message:@"Choose startup & trip end voice greeting language."];NSInteger cur=[[NSUserDefaults standardUserDefaults] integerForKey:@"TRDVoiceLanguage"];NSArray *names=@[@"English (Samantha Enhanced)",@"ภาษาไทย (Thai Kanya)",@"Muted (Off)"];for(NSInteger i=0;i<3;i++){NSString *title=[NSString stringWithFormat:@"%@%@",i==cur?@"✓  ":@"",names[i]];[m addAction:[TRDSettingAction actionWithTitle:title style:0 handler:^(TRDSettingAction *a){[[NSUserDefaults standardUserDefaults] setInteger:i forKey:@"TRDVoiceLanguage"];[[NSUserDefaults standardUserDefaults] synchronize];[self previewWelcome];}]];}[self presentSettingsMenu:m];}
-(void)displaySettings{TRDSettingsMenu *m=[self settingsMenu:@"DAY / NIGHT" message:@"Auto follows the iPad's local time. Manual stays until changed."];NSArray *names=@[@"Auto (06:00-18:00 day)",@"Day",@"Night"];for(NSInteger i=0;i<3;i++)[m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"%@%@",i==self.displayMode?@"✓  ":@"",names[i]] style:0 handler:^(TRDSettingAction *a){[self setDisplayModeNumber:@(i)];}]];[self presentSettingsMenu:m];}
-(void)setDisplayModeNumber:(NSNumber *)number{self.displayMode=MAX(0,MIN(2,number.integerValue));[[NSUserDefaults standardUserDefaults]setInteger:self.displayMode forKey:@"TRDDisplayMode"];[[NSUserDefaults standardUserDefaults]synchronize];[self applyDisplaySchedule];}
-(void)applyDisplaySchedule{NSInteger hour=[[NSCalendar currentCalendar]component:NSCalendarUnitHour fromDate:[NSDate date]];[self applyHour:@(hour)];}
-(void)applyHour:(NSNumber *)hour{BOOL night=self.displayMode==2||(self.displayMode==0&&TRDNightHour(hour.integerValue));if(night!=self.nightMode)[self toggleNight];[self restoreDisplayBrightness];[self.nightButton setTitle:self.displayMode==0?(night?@"AUTO / NIGHT":@"AUTO / DAY"):(night?@"NIGHT":@"DAY") forState:UIControlStateNormal];}
-(void)themeSettings{TRDSettingsMenu *m=[self settingsMenu:@"DRIVE MODE / THEME" message:@"Keep the TRD layout. Choose your drive profile."];NSArray *names=@[@"SPORT (TRD Red)",@"NORMAL (Ice Blue)",@"ECO (Prius Green)"];for(NSInteger i=0;i<3;i++)[m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"%@%@",i==TRDTheme?@"✓  ":@"",names[i]] style:0 handler:^(TRDSettingAction *a){[self setThemeNumber:@(i)];}]];[self presentSettingsMenu:m];}
-(void)setThemeNumber:(NSNumber *)number{TRDTheme=MAX(0,MIN(2,number.integerValue));[[NSUserDefaults standardUserDefaults]setInteger:TRDTheme forKey:@"TRDTheme"];[[NSUserDefaults standardUserDefaults]synchronize];[self applyTheme];}
-(void)redrawIcons:(UIView *)view{if([view isKindOfClass:[DashIcon class]])[view setNeedsDisplay];for(UIView *v in view.subviews)[self redrawIcons:v];}
-(void)applyTheme{TRDLowLight=self.nightMode;UIColor *c=TRDAccent();NSString *mode=TRDDriveModeName(TRDTheme);self.heading.text=[NSString stringWithFormat:@"PRIUS  TRD  /  %@",mode];[self.modeButton setTitle:[NSString stringWithFormat:@"[ %@ ]",mode] forState:UIControlStateNormal];[self.modeButton setTitleColor:c forState:UIControlStateNormal];self.modeButton.layer.borderColor=c.CGColor;self.modeButton.backgroundColor=[c colorWithAlphaComponent:.12];self.driveCameraButton.backgroundColor=[c colorWithAlphaComponent:.20];self.driveCameraButton.layer.borderColor=[c colorWithAlphaComponent:.8].CGColor;self.clock.textColor=[UIColor colorWithWhite:self.nightMode?.78:1 alpha:1];self.speed.textColor=self.clock.textColor;self.song.textColor=self.nightMode?[UIColor colorWithRed:.78 green:.64 blue:.38 alpha:1]:[UIColor colorWithRed:1 green:.78 blue:.42 alpha:1];self.heading.textColor=c;self.musicHeading.textColor=c;self.unit.textColor=c;self.artPlaceholder.textColor=c;self.trackProgress.progressTintColor=c;self.progress.strokeColor=c.CGColor;[self.nightButton setTitleColor:c forState:0];self.nightButton.layer.borderColor=c.CGColor;self.nightButton.backgroundColor=[c colorWithAlphaComponent:.10];[self.driveEQ setTitleColor:c forState:0];self.driveEQ.layer.borderColor=[c colorWithAlphaComponent:.4].CGColor;self.driveEQ.backgroundColor=[c colorWithAlphaComponent:.10];self.sourceBadge.backgroundColor=[c colorWithAlphaComponent:.28];self.sourceBadge.layer.borderColor=[c colorWithAlphaComponent:.65].CGColor;for(UIButton *b in self.cards){[b viewWithTag:102].backgroundColor=c;b.layer.borderColor=[c colorWithAlphaComponent:.3].CGColor;((UILabel *)[b viewWithTag:100]).textColor=b.tag==1?c:[UIColor whiteColor];}for(UIButton *b in self.controls.subviews){b.backgroundColor=[c colorWithAlphaComponent:.10];b.layer.borderColor=[c colorWithAlphaComponent:.35].CGColor;[b setTitleColor:c forState:0];}[self.radioButton setTitleColor:c forState:0];self.radioButton.layer.borderColor=[c colorWithAlphaComponent:.4].CGColor;self.driveLeftCard.layer.borderColor=[c colorWithAlphaComponent:.35].CGColor;self.driveRightCard.layer.borderColor=[c colorWithAlphaComponent:.35].CGColor;[self.panel setNeedsDisplay];[self.audioBars setNeedsDisplay];[self redrawIcons:self.view];[self refreshClockHud];[self.view setNeedsLayout];}
-(void)screenOff{
 [UIApplication sharedApplication].idleTimerDisabled=NO;
 [UIScreen mainScreen].brightness=0.0;
 if([self.gps respondsToSelector:@selector(setAllowsBackgroundLocationUpdates:)])self.gps.allowsBackgroundLocationUpdates=NO;
 [self.gps stopUpdatingLocation];
 [[TRDOBDClient sharedClient] stopScanning];
 if(self.radioPlayer){[self.radioPlayer pause];self.radioPlayer=nil;}
 [self.audioBars stop];
 [self.driveCar stop];
 [self.timer invalidate];
 self.timer=nil;
 [self saveTrip];
 [self syncTripSlotsDelta:YES];
 [self releaseTransientSpeechAudio:YES];
 notify_post("com.codex.trd.sleep");
}
static AVSpeechSynthesizer *gTRDWelcomeSynth;
static NSTimer *gTRDWelcomeBTTimer;
static NSDate *gTRDWelcomeWaitStart;
static BOOL gTRDWelcomeSpoken;
static NSUInteger gTRDSpeechGen = 0;

-(void)releaseTransientSpeechAudio:(BOOL)stopSpeaking{
 gTRDSpeechGen++;
 if(stopSpeaking && gTRDWelcomeSynth && gTRDWelcomeSynth.isSpeaking){
  [gTRDWelcomeSynth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
 }
 if(!self.radioPlayer && self.ownsSpeechAudioSession){
  self.ownsSpeechAudioSession=NO;
  @try {
   AVAudioSession *session=[AVAudioSession sharedInstance];
   [session overrideOutputAudioPort:AVAudioSessionPortOverrideNone error:nil];
   [session setCategory:AVAudioSessionCategoryAmbient withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
   [session setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
  } @catch(NSException *e){}
  notify_post("com.codex.trd.music.refresh");
 }
}

-(void)scheduleSpeechAudioReleaseAfter:(NSTimeInterval)initialDelay gen:(NSUInteger)gen{
 __weak typeof(self) weakSelf=self;
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(initialDelay*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
  Dashboard *v=weakSelf;
  if(!v || gen!=gTRDSpeechGen)return;
  if(gTRDWelcomeSynth && gTRDWelcomeSynth.isSpeaking){
   [v scheduleSpeechAudioReleaseAfter:1.0 gen:gen];
   return;
  }
  if(!v.radioPlayer && v.ownsSpeechAudioSession){
   v.ownsSpeechAudioSession=NO;
   @try {
    AVAudioSession *session=[AVAudioSession sharedInstance];
    [session overrideOutputAudioPort:AVAudioSessionPortOverrideNone error:nil];
    [session setCategory:AVAudioSessionCategoryAmbient withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
    [session setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
   } @catch(NSException *e){}
   notify_post("com.codex.trd.music.refresh");
  }
 });
}

-(BOOL)isCarBluetoothReady{
 AVAudioSession *session=[AVAudioSession sharedInstance];
 for(AVAudioSessionPortDescription *port in session.currentRoute.outputs){
  NSString *type=port.portType;
  if([type isEqual:AVAudioSessionPortBluetoothA2DP]||[type isEqual:AVAudioSessionPortBluetoothHFP]||[type isEqual:AVAudioSessionPortBluetoothLE]){
   return YES;
  }
 }
 return NO;
}

static void TRDEnqueueCalmSpeech(AVSpeechSynthesizer *synth, NSArray *sentences, NSString *langCode, float rate) {
 AVSpeechSynthesisVoice *v=[AVSpeechSynthesisVoice voiceWithLanguage:langCode];
 for(NSUInteger i=0;i<sentences.count;i++){
  NSString *s=sentences[i];
  if(!s.length)continue;
  AVSpeechUtterance *utt=[AVSpeechUtterance speechUtteranceWithString:s];
  if(v)utt.voice=v;
  utt.rate=rate;
  utt.pitchMultiplier=1.0f;
  utt.preUtteranceDelay=(i==0)?0.08f:0.0f;
  utt.postUtteranceDelay=(i+1<sentences.count)?0.12f:0.05f;
  utt.volume=1.0f;
  [synth speakUtterance:utt];
 }
}

-(void)speakWelcomeMessage{
 dispatch_async(dispatch_get_main_queue(), ^{
  if(gTRDWelcomeSpoken) return;
  gTRDWelcomeSpoken=YES;
  if(gTRDWelcomeBTTimer){
   [gTRDWelcomeBTTimer invalidate];
   gTRDWelcomeBTTimer=nil;
  }
  NSInteger voiceLang=[[NSUserDefaults standardUserDefaults] integerForKey:@"TRDVoiceLanguage"];
  if(voiceLang==2){
   if(self.welcome){
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideWelcome) object:nil];
    [self performSelector:@selector(hideWelcome) withObject:nil afterDelay:3.2];
   }
   return;
  }
  @try {
   AVAudioSession *session=[AVAudioSession sharedInstance];
   [session overrideOutputAudioPort:AVAudioSessionPortOverrideNone error:nil];
   [session setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers|AVAudioSessionCategoryOptionDuckOthers error:nil];
   [session setActive:YES error:nil];
   self.ownsSpeechAudioSession=YES;
   if(!gTRDWelcomeSynth) gTRDWelcomeSynth=[[AVSpeechSynthesizer alloc]init];
   if([gTRDWelcomeSynth isSpeaking]){
    [gTRDWelcomeSynth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
   }
   NSInteger hour=[[NSCalendar currentCalendar] component:NSCalendarUnitHour fromDate:[NSDate date]];
   NSString *langCode;
   float rate;
   NSMutableArray *sentences=[NSMutableArray array];

   NSUserDefaults *pW=[NSUserDefaults standardUserDefaults];
   double totalKm=[pW doubleForKey:@"TRDTotalOdometer"];
   double lastService=[pW doubleForKey:@"TRDLastServiceKm"];
   double serviceInterval=[pW doubleForKey:@"TRDServiceInterval"]?:10000.0;
   double dueIn=serviceInterval-(totalKm-lastService);
   BOOL serviceWarning=(dueIn<=500.0 && totalKm>0);
   BOOL rain=self.rainDetected;

   if(voiceLang==1){ // Thai
    langCode=@"th-TH";
    rate=0.46f;
    if(hour>=5 && hour<12){
     [sentences addObject:@"อรุณสวัสดิ์ครับคุณพีพุท ระบบพร้อมใช้งาน ขอให้เป็นวันที่ดีและเดินทางปลอดภัยนะครับ"];
    }else if(hour>=12 && hour<18){
     [sentences addObject:@"สวัสดีตอนบ่ายครับคุณพีพุท ระบบพร้อมใช้งาน ขอให้ขับรถอย่างมีความสุขและเดินทางปลอดภัยนะครับ"];
    }else{
     [sentences addObject:@"สวัสดีตอนค่ำครับคุณพีพุท ระบบพร้อมใช้งาน ขอให้เดินทางปลอดภัยในค่ำคืนนี้นะครับ"];
    }
    if(rain){
     [sentences addObject:@"วันนี้มีรายงานฝนตกในพื้นที่ โปรดขับขี่ด้วยความระมัดระวังนะครับ"];
    }else if(serviceWarning){
     [sentences addObject:@"แจ้งเตือน ใกล้ถึงระยะเปลี่ยนถ่ายน้ำมันเครื่องแล้วครับ"];
    }
   }else{ // English default
    langCode=@"en-US";
    rate=0.44f;
    if(hour>=5 && hour<12){
     [sentences addObject:@"Good morning, PeePut. System is ready. Have a productive day and travel safely."];
    }else if(hour>=12 && hour<18){
     [sentences addObject:@"Good afternoon, PeePut. System is ready. Enjoy your drive and travel safely."];
    }else{
     [sentences addObject:@"Good evening, PeePut. System is ready. Enjoy your drive and travel safely tonight."];
    }
    if(rain){
     [sentences addObject:@"Rain is reported in your area. Drive carefully on wet roads."];
    }else if(serviceWarning){
     [sentences addObject:@"Maintenance reminder. Engine oil service is due soon."];
    }
   }
   TRDEnqueueCalmSpeech(gTRDWelcomeSynth, sentences, langCode, rate);
   [self scheduleSpeechAudioReleaseAfter:4.5 gen:++gTRDSpeechGen];
  } @catch(NSException *e){}
 });
}

-(void)speakGoodbyeMessage{
 dispatch_async(dispatch_get_main_queue(), ^{
  NSInteger voiceLang=[[NSUserDefaults standardUserDefaults] integerForKey:@"TRDVoiceLanguage"];
  if(voiceLang==2) return;
  @try {
   AVAudioSession *session=[AVAudioSession sharedInstance];
   [session overrideOutputAudioPort:AVAudioSessionPortOverrideNone error:nil];
   [session setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers|AVAudioSessionCategoryOptionDuckOthers error:nil];
   [session setActive:YES error:nil];
   self.ownsSpeechAudioSession=YES;
   if(!gTRDWelcomeSynth) gTRDWelcomeSynth=[[AVSpeechSynthesizer alloc]init];
   if([gTRDWelcomeSynth isSpeaking]){
    [gTRDWelcomeSynth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
   }
   NSString *langCode;
   float rate;
   NSMutableArray *sentences=[NSMutableArray array];
   NSInteger eco = self.ecoScore > 0 ? self.ecoScore : 95;
   if(voiceLang==1){
    langCode=@"th-TH";
    rate=0.46f;
    [sentences addObject:@"สิ้นสุดการเดินทาง"];
    [sentences addObject:[NSString stringWithFormat:@"คะแนนขับขี่ประหยัดพลังงาน %ld เต็ม 100", (long)eco]];
    if(eco >= 85){
     [sentences addObject:@"ขับขี่ได้นุ่มนวลยอดเยี่ยมมากครับคุณพีพุท"];
    }else{
     [sentences addObject:@"ขอบคุณครับคุณพีพุท ขอให้เป็นวันที่ดีนะครับ"];
    }
   }else{
    langCode=@"en-US";
    rate=0.44f;
    [sentences addObject:@"Trip completed."];
    [sentences addObject:[NSString stringWithFormat:@"Your eco drive score is %ld out of 100.", (long)eco]];
    if(eco >= 85){
     [sentences addObject:@"Excellent and smooth driving, PeePut."];
    }else{
     [sentences addObject:@"Goodbye, PeePut. Have a nice day."];
    }
   }
   TRDEnqueueCalmSpeech(gTRDWelcomeSynth, sentences, langCode, rate);
   [self scheduleSpeechAudioReleaseAfter:4.5 gen:++gTRDSpeechGen];
  } @catch(NSException *e){}
 });
}

-(void)checkWelcomeBluetoothReady{
 if(!self.welcome || gTRDWelcomeSpoken){
  [gTRDWelcomeBTTimer invalidate];
  gTRDWelcomeBTTimer=nil;
  return;
 }
 BOOL btReady=[self isCarBluetoothReady];
 NSTimeInterval elapsed=gTRDWelcomeWaitStart?[[NSDate date] timeIntervalSinceDate:gTRDWelcomeWaitStart]:0;
 NSInteger voiceLang=[[NSUserDefaults standardUserDefaults] integerForKey:@"TRDVoiceLanguage"];
 if(btReady){
  [gTRDWelcomeBTTimer invalidate];
  gTRDWelcomeBTTimer=nil;
  if(self.welcome.tagline){
   if(voiceLang==1){
    self.welcome.tagline.text=@"เชื่อมต่อ PRIUS AUDIO สำเร็จ  •  ระบบพร้อม";
    self.welcome.tagline.font=[UIFont systemFontOfSize:15];
   }else{
    self.welcome.tagline.attributedText=[[NSAttributedString alloc]initWithString:@"CONNECTED TO PRIUS  •  SYSTEM READY" attributes:@{NSKernAttributeName:@2.5}];
    self.welcome.tagline.font=[UIFont systemFontOfSize:13];
   }
  }
  [self performSelector:@selector(speakWelcomeMessage) withObject:nil afterDelay:0.35];
 }else if(elapsed>=5.0){
  [gTRDWelcomeBTTimer invalidate];
  gTRDWelcomeBTTimer=nil;
  if(self.welcome.tagline){
   if(voiceLang==1){
    self.welcome.tagline.text=@"ยินดีต้อนรับ... ขอให้ขับรถอย่างสนุก... และเดินทางปลอดภัยนะครับ";
    self.welcome.tagline.font=[UIFont systemFontOfSize:15];
   }else{
    self.welcome.tagline.attributedText=[[NSAttributedString alloc]initWithString:@"SYSTEM READY  •  HAVE A SAFE DRIVE" attributes:@{NSKernAttributeName:@2.5}];
    self.welcome.tagline.font=[UIFont systemFontOfSize:13];
   }
  }
  [self speakWelcomeMessage];
 }
}

-(void)showAutomaticWelcome{
 NSUserDefaults *p=[NSUserDefaults standardUserDefaults];
 NSMutableDictionary *state=[[p dictionaryForKey:@"TRDWelcomePowerState"]mutableCopy]?:[NSMutableDictionary dictionary];
 if(!TRDWelcomeTake(state))return;
 [p setObject:state forKey:@"TRDWelcomePowerState"];
 [p synchronize];
 [self showWelcome];
}

-(void)showWelcomeWaitingForCar:(BOOL)waitForCar{
 [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideTripSummary) object:nil];
 if(self.tripSummaryCard){
  [self.tripSummaryCard removeFromSuperview];
  self.tripSummaryCard=nil;
 }
 [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideWelcome) object:nil];
 [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(speakWelcomeMessage) object:nil];
 if(gTRDWelcomeBTTimer){
  [gTRDWelcomeBTTimer invalidate];
  gTRDWelcomeBTTimer=nil;
 }
 [self.welcome removeFromSuperview];
 self.welcome=[CarWelcome new];
 self.welcome.frame=self.view.bounds;
 self.welcome.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
 [self.welcome addGestureRecognizer:[[UITapGestureRecognizer alloc]initWithTarget:self action:@selector(hideWelcome)]];
 self.welcome.layer.zPosition=99998.0;
 [self.view addSubview:self.welcome];
 [self.view bringSubviewToFront:self.welcome];
 CarWelcome *welcome=self.welcome;
 welcome.alpha=0;
 welcome.name.alpha=0;
 welcome.tagline.alpha=0;
 [UIView animateWithDuration:.45 animations:^{welcome.alpha=1;}];
 [UIView animateWithDuration:.45 delay:.15 options:UIViewAnimationOptionCurveEaseOut animations:^{welcome.name.alpha=1;welcome.tagline.alpha=1;} completion:nil];
 
 gTRDWelcomeSpoken=NO;
 gTRDWelcomeWaitStart=[NSDate date];
 NSInteger voiceLang=[[NSUserDefaults standardUserDefaults] integerForKey:@"TRDVoiceLanguage"];
 
 if([self isCarBluetoothReady] || !waitForCar){
  if([self isCarBluetoothReady]){
   if(voiceLang==1){
    welcome.tagline.text=@"เชื่อมต่อ PRIUS AUDIO สำเร็จ  •  ระบบไฮบริดพร้อม";
    welcome.tagline.font=[UIFont systemFontOfSize:15];
   }else{
    welcome.tagline.attributedText=[[NSAttributedString alloc]initWithString:@"CONNECTED TO PRIUS  •  SYSTEM READY" attributes:@{NSKernAttributeName:@2.5}];
    welcome.tagline.font=[UIFont systemFontOfSize:13];
   }
  }else{
   if(voiceLang==1){
    welcome.tagline.text=@"ยินดีต้อนรับครับ พี่พุธ • ขอให้ขับรถอย่างสนุก และเดินทางปลอดภัยครับ";
    welcome.tagline.font=[UIFont systemFontOfSize:15];
   }else{
    welcome.tagline.attributedText=[[NSAttributedString alloc]initWithString:@"SYSTEM READY  •  HAVE A SAFE DRIVE" attributes:@{NSKernAttributeName:@2.5}];
    welcome.tagline.font=[UIFont systemFontOfSize:13];
   }
  }
  [self performSelector:@selector(speakWelcomeMessage) withObject:nil afterDelay:0.4];
  [self performSelector:@selector(hideWelcome) withObject:nil afterDelay:4.5];
 }else{
  if(voiceLang==1){
   welcome.tagline.text=@"กำลังเชื่อมต่อ PRIUS AUDIO...";
   welcome.tagline.font=[UIFont systemFontOfSize:15];
  }else{
   welcome.tagline.attributedText=[[NSAttributedString alloc]initWithString:@"CONNECTING TO PRIUS AUDIO..." attributes:@{NSKernAttributeName:@2.0}];
   welcome.tagline.font=[UIFont systemFontOfSize:13];
  }
  [self performSelector:@selector(hideWelcome) withObject:nil afterDelay:4.5];
  gTRDWelcomeBTTimer=[NSTimer scheduledTimerWithTimeInterval:0.2 target:self selector:@selector(checkWelcomeBluetoothReady) userInfo:nil repeats:YES];
 }
}

-(void)showWelcome{
 if(self.welcome) return;
 // Never interrupt active driving, non-Park gear, active trip, or Drive/Map/CarPlay mode
 TRDOBDClient *obd = [TRDOBDClient sharedClient];
 double gpsKmh = (self.gps.location && self.gps.location.speed >= 0) ? (self.gps.location.speed * 3.6) : 0.0;
 double spd = (obd.isConnected && obd.obdInitialized) ? MAX(0.0, obd.currentSpeedKmh) : gpsKmh;
 if(spd >= 2.0) return;
 if(obd.isConnected && obd.currentGear.length && ![obd.currentGear isEqualToString:@"P"]) return;
 if(self.driveMode || self.mapMode || self.carplayMode) return;
 if(self.trip && self.trip.meters >= 100.0) return;
 static NSTimeInterval lastWelcomeTime = 0;
 NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
 if(lastWelcomeTime > 0 && (now - lastWelcomeTime < 600.0)) return;
 lastWelcomeTime = now;
 [self showWelcomeWaitingForCar:NO];
}

-(void)previewWelcome{
 [self showWelcomeWaitingForCar:NO];
}

-(void)hideWelcome{
 [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideWelcome) object:nil];
 [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(speakWelcomeMessage) object:nil];
 if(gTRDWelcomeBTTimer){
  [gTRDWelcomeBTTimer invalidate];
  gTRDWelcomeBTTimer=nil;
 }
 if(!self.welcome) return;
 CarWelcome *view=self.welcome;
 self.welcome=nil;
 view.userInteractionEnabled=NO;
 [UIView animateWithDuration:.25 animations:^{view.alpha=0;} completion:^(BOOL done){
  [view removeFromSuperview];
  [self.view setNeedsLayout];
  @try {
   if(!self.radioPlayer){
    AVAudioSession *session=[AVAudioSession sharedInstance];
    [session overrideOutputAudioPort:AVAudioSessionPortOverrideNone error:nil];
    [session setCategory:AVAudioSessionCategoryAmbient withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
    if(!gTRDWelcomeSynth || !gTRDWelcomeSynth.isSpeaking){
     self.ownsSpeechAudioSession=NO;
     [session setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
    }
   }
  } @catch(NSException *e){}
  notify_post("com.codex.trd.music.refresh");
 }];
}
-(void)previewWelcomeCapture{[self showWelcome];[self.welcome layoutIfNeeded];[self capture];}
-(void)soundProfileSettings{NSMutableDictionary *cfg=[[NSDictionary dictionaryWithContentsOfFile:TRDProfilesPath]mutableCopy]?:[NSMutableDictionary dictionary];BOOL enabled=[cfg[@"enabled"]boolValue];TRDSettingsMenu *m=[self settingsMenu:@"SOUND PROFILES" message:@"Presets follow the app playing audio. Choosing a preset in EQE also remembers it for that app."];[m addAction:[TRDSettingAction actionWithTitle:enabled?@"Automatic sound: ON (tap to turn off)":@"Automatic sound: OFF (tap to turn on)" style:0 handler:^(TRDSettingAction *a){NSMutableDictionary *next=[[NSDictionary dictionaryWithContentsOfFile:TRDProfilesPath]mutableCopy]?:[NSMutableDictionary dictionary];next[@"enabled"]=@(!enabled);[next writeToFile:TRDProfilesPath atomically:YES];TRDProfileChanged();[self soundProfileSettings];}]];NSArray *names=@[@"Music / audioNINJA",@"YouTube"],*ids=@[@"com.legacymusic.app",@"com.himais0giiiin.ytnine"];for(NSInteger i=0;i<names.count;i++){NSString *bundle=ids[i],*label=names[i];NSString *title=[NSString stringWithFormat:@"%@: %@",label,cfg[@"profiles"][bundle]?:@"Flat"];[m addAction:[TRDSettingAction actionWithTitle:title style:0 handler:^(TRDSettingAction *a){[self chooseProfile:bundle title:label];}]];}[self presentSettingsMenu:m];}
-(void)chooseProfile:(NSString *)bundle title:(NSString *)title{TRDSettingsMenu *m=[self settingsMenu:title message:@"Used automatically when this app becomes the audio source."];for(NSString *name in TRDProfileNames())[m addAction:[TRDSettingAction actionWithTitle:name style:0 handler:^(TRDSettingAction *a){NSMutableDictionary *cfg=[[NSDictionary dictionaryWithContentsOfFile:TRDProfilesPath]mutableCopy]?:[NSMutableDictionary dictionary];NSMutableDictionary *profiles=[cfg[@"profiles"]mutableCopy]?:[NSMutableDictionary dictionary];profiles[bundle]=name;cfg[@"profiles"]=profiles;[cfg writeToFile:TRDProfilesPath atomically:YES];TRDProfileChanged();[self soundProfileSettings];}]];[self presentSettingsMenu:m];}

-(void)restoreDisplayBrightness{
 if([UIApplication sharedApplication].applicationState==UIApplicationStateBackground)return;
 UIDeviceBatteryState bat=[UIDevice currentDevice].batteryState;
 BOOL powered=(bat==UIDeviceBatteryStateCharging||bat==UIDeviceBatteryStateFull);
 [UIApplication sharedApplication].idleTimerDisabled=powered;
 while([UIApplication sharedApplication].isIgnoringInteractionEvents)[[UIApplication sharedApplication] endIgnoringInteractionEvents];
 self.view.userInteractionEnabled=YES;
 self.view.window.userInteractionEnabled=YES;
 NSInteger curHour=[[NSCalendar currentCalendar]component:NSCalendarUnitHour fromDate:[NSDate date]];
 NSUserDefaults *bUd=[NSUserDefaults standardUserDefaults];
 double nbCfg=[bUd objectForKey:@"TRDNightBrightness"]?[bUd doubleForKey:@"TRDNightBrightness"]:0.08;
 if(nbCfg<0.04 || nbCfg>0.30) nbCfg=0.08;
 CGFloat target=self.nightMode?((self.displayMode==0 && curHour==18)?MAX(0.15, (CGFloat)nbCfg):(CGFloat)nbCfg):.95;
 [UIScreen mainScreen].brightness=target;
 if(!self.timer || ![self.timer isValid]){
  self.timer=[NSTimer timerWithTimeInterval:1 target:self selector:@selector(update) userInfo:nil repeats:YES];
  self.timer.tolerance=.25;
  [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
 }
 [self startGPS];
}

-(void)openCamera{[self prepareForExternalAppLaunch];notify_post("com.codex.trd.network.camera");[self launchBundleApp:@"com.codex.h109viewer"];}
-(void)toggleCalmDrive{self.calmDrive=!self.calmDrive;[[NSUserDefaults standardUserDefaults]setBool:self.calmDrive forKey:@"TRDCalmDrive"];[[NSUserDefaults standardUserDefaults]synchronize];[self applyMotionPolicy];[self refreshSpeed];[self.view setNeedsLayout];}
-(void)applyMotionPolicy{BOOL calm=self.driveMode&&self.calmDrive;self.audioBars.hidden=!self.musicMode;self.audioBars.multicolor=self.musicMode;if(!self.musicMode||[UIApplication sharedApplication].applicationState==UIApplicationStateBackground){if(self.audioBars.refreshTimer)[self.audioBars stop];}else [self.audioBars start];if(calm)[self.driveCar stop];}
-(void)refreshAudioRoute{
 AVAudioSession *session=[AVAudioSession sharedInstance];AVAudioSessionPortDescription *port=session.currentRoute.outputs.firstObject;NSString *type=port.portType,*name=port.portName;NSString *route=@"NO AUDIO OUTPUT",*shortName=@"NO OUTPUT";
 if([type isEqual:AVAudioSessionPortBuiltInSpeaker]){route=@"IPAD SPEAKER";shortName=@"SPEAKER";}
 else if([type isEqual:AVAudioSessionPortBluetoothA2DP]||[type isEqual:AVAudioSessionPortBluetoothHFP]||[type isEqual:AVAudioSessionPortBluetoothLE]){BOOL car=[name caseInsensitiveCompare:@"CAR MULTIMEDIA"]==NSOrderedSame&&name.length;route=car?@"CAR BLUETOOTH":@"BLUETOOTH AUDIO";shortName=car?@"CAR BT":@"BLUETOOTH";}
 else if([type isEqual:AVAudioSessionPortHeadphones]){route=@"HEADPHONES";shortName=route;}
 else if([type isEqual:AVAudioSessionPortLineOut]){route=@"AUX OUTPUT";shortName=@"AUX";}
 else if([type isEqual:AVAudioSessionPortUSBAudio]){route=@"USB AUDIO";shortName=@"USB";}
 else if([type isEqual:AVAudioSessionPortAirPlay]){route=@"AIRPLAY";shortName=route;}
 else if(type.length){route=@"EXTERNAL AUDIO";shortName=@"EXTERNAL";}
 self.audioOutput=route;self.audioOutputShort=shortName;self.audioDevice=name?:@"";self.outputVolume=isfinite(session.outputVolume)?MAX(0,MIN(1,session.outputVolume)):-1;
 NSString *level=self.outputVolume<0?@"VOLUME UNKNOWN":self.outputVolume<.005?@"MUTED":[NSString stringWithFormat:@"VOL %.0f%%",self.outputVolume*100];
 if(self.carplayMode||self.mapMode||self.tripMode){
  NSString *newCarStatus=[NSString stringWithFormat:@"%@  ·  %@",route,level];
  if(![self.carStatus.text isEqualToString:newCarStatus]){self.carStatus.text=newCarStatus;self.carStatus.accessibilityLabel=newCarStatus;}
  self.carStatus.textColor=[UIColor whiteColor];
 }
}
-(void)audioOutputSettings{[self refreshAudioRoute];TRDSettingsMenu *m=[self settingsMenu:@"AUDIO OUTPUT" message:[NSString stringWithFormat:@"%@%@\nUse iPad volume buttons or your car stereo.",self.carStatus.text,([self.audioOutput isEqual:@"CAR BLUETOOTH"]||[self.audioOutput isEqual:@"BLUETOOTH AUDIO"]||[self.audioOutput isEqual:@"AIRPLAY"])&&self.audioDevice.length?[@" · "stringByAppendingString:self.audioDevice]:@""]];[m addAction:[TRDSettingAction actionWithTitle:@"Open iPad Settings" style:0 handler:^(TRDSettingAction *a){[self send:@"com.apple.Preferences"];}]];[self presentSettingsMenu:m];}
-(void)refreshStatusStrip{
 CLAuthorizationStatus auth=[CLLocationManager authorizationStatus];
 NSString *gps=(auth==kCLAuthorizationStatusDenied||auth==kCLAuthorizationStatusRestricted)?@"DISABLED":self.gpsLive?@"LIVE":self.hadGPSSpeed?@"LOST":@"NO FIX";
 NSArray *values=@[self.statusCar?:@"UNKNOWN",self.statusWiFi?:@"NO NETWORK",self.audioOutputShort?:@"NO OUTPUT",gps,self.statusPower?:@"UNKNOWN"];
 for(NSUInteger i=0;i<self.statusChips.count;i++){
  UILabel *label=(UILabel *)[self.statusChips[i]viewWithTag:302];
  UILabel *title=(UILabel *)[self.statusChips[i]viewWithTag:301];
  if(i==2){
   NSString *newAudioTitle=self.outputVolume<0?@"AUDIO":self.outputVolume<.005?@"AUDIO MUTED":[NSString stringWithFormat:@"AUDIO %.0f%%",self.outputVolume*100];
   if(![title.text isEqualToString:newAudioTitle])title.text=newAudioTitle;
  }
  NSString *value=values[i];
  if(i==0){
   if([value isEqual:@"DISCONNECTED"])value=@"NO LINK";
   else if([value isEqual:@"CONNECTED"])value=@"CONNECTED";
   else if([value isEqual:@"NOT PAIRED"])value=@"UNPAIRED";
  }
  if(![label.text isEqualToString:value])label.text=value;
  BOOL good=(i==0&&[values[i]isEqual:@"CONNECTED"])||(i==3&&self.gpsLive);
  label.textColor=good?[UIColor colorWithRed:.30 green:self.nightMode?.58:.8 blue:.48 alpha:1]:[UIColor colorWithWhite:self.nightMode?.58:.8 alpha:1];
  ((UIView *)self.statusChips[i]).accessibilityLabel=[NSString stringWithFormat:@"%@: %@",@[@"Car Bluetooth",@"Wi-Fi",@"Audio output",@"GPS",@"Power"][i],values[i]];
 }
}


-(void)captureLifecycle{}

-(void)gpsSettings{[self captureGPSState];NSString *message=[NSString stringWithFormat:@"Location %@ / permission %d / updates %lu\nAccuracy %.0f m / speed %.1f m/s\nLocation-only fixes do not provide driving speed.",[CLLocationManager locationServicesEnabled]?@"ON":@"OFF",[CLLocationManager authorizationStatus],(unsigned long)self.gpsUpdates,self.fix?self.fix.horizontalAccuracy:-1,self.fix?self.fix.speed:-1];TRDSettingsMenu *m=[self settingsMenu:@"GPS STATUS" message:message];[m addAction:[TRDSettingAction actionWithTitle:@"Restart GPS updates" style:0 handler:^(TRDSettingAction *a){[self restartGPS];}]];[self presentSettingsMenu:m];}
-(void)statusChipTapped:(UIButton *)b{NSInteger idx=b.tag-310;if(idx==0)[self carBtSettings];else if(idx==1)[self wifiSettings];else if(idx==2)[self audioOutputSettings];else if(idx==3)[self gpsSettings];else if(idx==4)[self powerSettings];}
-(void)carBtSettings{TRDSettingsMenu *m=[self settingsMenu:@"CAR BLUETOOTH" message:[NSString stringWithFormat:@"Status: %@\nTarget device: CAR MULTIMEDIA\nVehicle: Toyota Prius",self.statusCar?:@"UNKNOWN"]];[m addAction:[TRDSettingAction actionWithTitle:@"Open iPad Settings" style:0 handler:^(TRDSettingAction *a){[self send:@"com.apple.Preferences"];}]];[self presentSettingsMenu:m];}
-(void)wifiSettings{TRDSettingsMenu *m=[self settingsMenu:@"WI-FI NETWORK" message:[NSString stringWithFormat:@"Current SSID: %@\nConnected on iPad interface en0",self.statusWiFi?:@"NO NETWORK"]];[m addAction:[TRDSettingAction actionWithTitle:@"Open Wi-Fi Settings" style:0 handler:^(TRDSettingAction *a){[self send:@"com.apple.Preferences"];}]];[self presentSettingsMenu:m];}
-(void)powerSettings{TRDSettingsMenu *m=[self settingsMenu:@"POWER & DISPLAY" message:[NSString stringWithFormat:@"Battery / Charger: %@\nLighting: %@",self.statusPower?:@"UNKNOWN",self.nightMode?@"NIGHT":@"DAY"]];[m addAction:[TRDSettingAction actionWithTitle:@"Screen off - keep audio" style:0 handler:^(TRDSettingAction *a){[self screenOff];}]];[m addAction:[TRDSettingAction actionWithTitle:self.nightMode?@"Switch to Day mode":@"Switch to Night mode" style:0 handler:^(TRDSettingAction *a){[self setDisplayModeNumber:@(self.nightMode?1:2)];}]];[self presentSettingsMenu:m];}
