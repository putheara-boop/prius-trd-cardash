//
// TRDOBDClient.h - CarDash OBD2 / CAN-Bus Integration Module for Toyota Prius TRD
// Compatible with vLinker MC+ (Bluetooth 4.0 Low Energy / iOS 9 CoreBluetooth)
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreBluetooth/CoreBluetooth.h>

extern NSString * const TRDOBDDataDidUpdateNotification;
extern NSString * const TRDOBDConnectionStateChangedNotification;
extern NSString * const TRDOBDGearChangedNotification;

@interface TRDOBDClient : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate>

+ (instancetype)sharedClient;

// Connection Status
@property (nonatomic, readonly) BOOL isConnected;
@property (nonatomic, copy, readonly) NSString *connectionStatus;
@property (nonatomic, copy, readonly) NSString *connectedDeviceName;
@property (nonatomic, copy, readonly) NSString *lastScanSummary;

// Live Powertrain Metrics
@property (nonatomic, assign, readonly) NSInteger engineRPM;         // 0 - 5500 RPM
@property (nonatomic, assign, readonly) CGFloat coolantTempC;        // Engine Coolant °C
@property (nonatomic, assign, readonly) CGFloat hybridBatterySOC;    // 0.0% - 100.0%
@property (nonatomic, assign, readonly) CGFloat inverterTempC;       // Inverter Coolant °C
@property (nonatomic, assign, readonly) CGFloat auxBatteryVoltage;    // 12V Battery Volts
@property (nonatomic, assign, readonly) CGFloat currentSpeedKmh;     // Speed from Wheel / OBD Sensors
@property (nonatomic, assign, readonly) CGFloat hvPackVoltage;       // 200-245V HV Battery Pack
@property (nonatomic, assign, readonly) CGFloat hvPackCurrent;       // Signed Amps (-200..+200A)
@property (nonatomic, assign, readonly) CGFloat hvDeltaSOC;          // Block SOC imbalance %
@property (nonatomic, assign, readonly) CGFloat hvBatteryTempC;      // HV Battery Avg Temp °C
@property (nonatomic, assign, readonly) CGFloat hvIntakeTempC;       // HV Cooling Intake °C
@property (nonatomic, assign, readonly) NSInteger mg1RPM;            // Generator MG1 RPM
@property (nonatomic, assign, readonly) NSInteger mg2RPM;            // Traction Motor MG2 RPM
@property (nonatomic, assign, readonly) CGFloat mg1TempC;            // MG1 Temp °C
@property (nonatomic, assign, readonly) CGFloat mg2TempC;            // MG2 Temp °C
@property (nonatomic, copy, readonly) NSArray<NSNumber *> *hvBlockVoltages;     // 14 Block Voltages
@property (nonatomic, copy, readonly) NSArray<NSNumber *> *hvBlockResistances;  // 14 Block mOhm
@property (nonatomic, assign, readonly) CGFloat hvBlockMinV;
@property (nonatomic, assign, readonly) CGFloat hvBlockMaxV;
@property (nonatomic, assign, readonly) BOOL parkSwitchEngaged;

// Fuel & Trip Cost Metrics
@property (nonatomic, assign, readonly) BOOL hasLiveFuelLevel;        // YES after real 7C0 2129 fuel tank frame
@property (nonatomic, assign, readonly) BOOL hasLiveMAFFuel;          // YES after real 0110 MAF flow frame
@property (nonatomic, assign, readonly) CGFloat fuelLevelPercent;     // 0% - 100%
@property (nonatomic, assign, readonly) CGFloat fuelRemainingLiters;  // Liters left in 45L tank
@property (nonatomic, assign, readonly) CGFloat fuelPricePerLiter;    // Baht / Liter (e.g. 39.84)
@property (nonatomic, assign, readonly) CGFloat tripFuelUsedLiters;   // Liters burned this trip
@property (nonatomic, assign, readonly) CGFloat tripFuelCostTHB;      // Baht spent this trip
@property (nonatomic, assign, readonly) CGFloat tripAverageKmPerL;    // km / L for this trip
@property (nonatomic, assign, readonly) CGFloat tripEVDistancePercent;// % driven in EV (0 RPM)
@property (nonatomic, assign, readonly) NSInteger selectedFuelTypeIndex; // 0=G95, 1=G91, 2=E20, 3=Prem95
@property (nonatomic, copy, readonly) NSString *selectedFuelTypeName;  // @"แก๊สโซฮอล์ 95"
@property (nonatomic, copy, readonly) NSString *oilPriceSource;        // @"ปตท. (PTT Station)"
@property (nonatomic, copy, readonly) NSString *oilPriceDate;          // Date of price
@property (nonatomic, assign, readonly) BOOL isLiveOilPriceActive;
@property (nonatomic, strong, readonly) NSDictionary *cachedPrices;

// Body & Door Sensors (Tesla/EV Style)
@property (nonatomic, copy, readonly) NSString *currentGear;          // @"P", @"R", @"N", @"D", @"B"
@property (nonatomic, assign, readonly) BOOL isReverseGear;           // YES when gear == @"R"
@property (nonatomic, assign, readonly) BOOL doorFrontLeftOpen;      // Front Left Door (Passenger on RHD)
@property (nonatomic, assign, readonly) BOOL doorFrontRightOpen;     // Front Right Door (Driver on RHD)
@property (nonatomic, assign, readonly) BOOL doorRearLeftOpen;       // Rear Left Door
@property (nonatomic, assign, readonly) BOOL doorRearRightOpen;      // Rear Right Door
@property (nonatomic, assign, readonly) BOOL trunkOpen;              // Hatch / Trunk
@property (nonatomic, assign, readonly) BOOL doorSensorsLive;        // YES when CAN 0x620 body frame received
@property (nonatomic, assign, readonly) BOOL headlightSensorsLive;    // YES when CAN 0x57F / 0x622 lighting frame received
@property (nonatomic, assign, readonly) BOOL tailLightsOn;            // Parking / Tail lights active
@property (nonatomic, assign, readonly) BOOL headlightsOn;            // Low-beam or High-beam headlights active
@property (nonatomic, assign, readonly) BOOL highBeamOn;              // High-beam active
@property (nonatomic, assign, readonly) BOOL turnLeftOn;              // Left turn signal active
@property (nonatomic, assign, readonly) BOOL turnRightOn;             // Right turn signal active
@property (nonatomic, assign, readonly) BOOL hazardOn;                // Hazard lights active (both left & right)
@property (nonatomic, copy, readonly) NSString *lightStateLabel;      // Short lighting state label
@property (nonatomic, assign, readonly) BOOL autoDoorLockEnabled;    // Auto-lock at >= 20 km/h via Body ECU 750
@property (nonatomic, assign, readonly) BOOL autoDoorUnlockOnParkEnabled; // Auto-unlock when shifting to P
@property (nonatomic, assign, readonly) BOOL autoDoorLockedForDrive; // YES once locked for current drive
@property (nonatomic, assign, readonly) CGFloat cabinTempC;          // A/C Inside Temp °C
@property (nonatomic, assign, readonly) CGFloat exteriorTempC;       // Outside Ambient Temp °C

// Brake & ABS Metrics (Prius ECB System)
@property (nonatomic, assign, readonly) BOOL brakeFluidNormal;
@property (nonatomic, assign, readonly) BOOL absSystemNormal;
@property (nonatomic, assign, readonly) BOOL brakeSensorLive;          // YES when CAN 0x224 BRAKE_MODULE frame received
@property (nonatomic, assign, readonly) BOOL brakePedalPressed;        // YES when brake pedal switch is pressed (even at 0 km/h)
@property (nonatomic, assign, readonly) CGFloat brakeAccumulatorPressureMPa;
@property (nonatomic, assign, readonly) CGFloat regenBrakingPowerKW;

// Smart HV Cooling Fan, DTC Scanner & Reverse Beep Customizer (Prius ZVW30)
@property (nonatomic, assign, readonly) CGFloat shortTermFuelTrimPct;   // 0106 STFT % (EGR/Injector health)
@property (nonatomic, assign, readonly) CGFloat longTermFuelTrimPct;    // 0107 LTFT % (EGR/Injector health)
@property (nonatomic, assign, readonly) BOOL hasLiveFuelTrim;
@property (nonatomic, assign, readonly) BOOL passengerSeatbeltBeepOff;  // 7C0 3BA7 passenger-only mute
- (BOOL)setPriusPassengerSeatbeltBeepOff:(BOOL)mutePassenger;
@property (nonatomic, assign, readonly) BOOL autoHVFanBoostEnabled;      // Auto-boost HV fan when >= 38.5 C
@property (nonatomic, assign, readonly) NSInteger manualHVFanSpeed;      // 0 = Auto, 1..6 = Manual speed
@property (nonatomic, assign, readonly) NSInteger activeHVFanCommanded;  // Current commanded fan speed (0..6)
@property (nonatomic, assign, readonly) NSInteger reverseBeepMode;       // -1 = Unknown, 0 = Continuous, 1 = Single Beep
@property (nonatomic, copy, readonly) NSString *reverseBeepStatusText;
@property (nonatomic, assign, readonly) BOOL dtcScanInProgress;
@property (nonatomic, copy, readonly) NSArray<NSString *> *detectedDTCs; // Formatted DTC strings with Thai descriptions
@property (nonatomic, copy, readonly) NSString *lastDTCScanTimeText;
@property (nonatomic, assign, readonly) CGFloat sessionPeakHVTempC;
@property (nonatomic, assign, readonly) CGFloat sessionPeakDeltaV;

// Controls
- (void)startScanning;
- (void)stopScanning;
- (void)ensureConnectedOrScan;
- (void)forceReconnect;
- (void)setCustomFuelPrice:(CGFloat)price;
- (void)selectFuelTypeIndex:(NSInteger)index;
- (void)fetchLiveOilPrices;
- (void)fetchLiveOilPricesForce:(BOOL)force;
- (void)resetTripFuel;
- (void)toggleTestBrakeWarning;
- (void)simulateHybridBatterySOC:(CGFloat)soc;
- (void)toggleTestReverseGear;
- (void)simulateGear:(NSString *)gear;
- (void)setAutoDoorLockEnabled:(BOOL)enabled;
- (void)setAutoDoorUnlockOnParkEnabled:(BOOL)enabled;
- (void)evaluateAutoDoorLockForSpeed:(CGFloat)kmh;
- (BOOL)requestDoorLock:(BOOL)lock;
- (void)setAutoHVFanBoostEnabled:(BOOL)enabled;
- (void)setManualHVFanSpeed:(NSInteger)speed;
- (BOOL)scanAllPriusDTCs;
- (void)simulateDemoPriusDTCs;
- (BOOL)clearAllPriusDTCs;
- (BOOL)queryPriusReverseBeepMode;
- (BOOL)setPriusReverseSingleBeep:(BOOL)singleBeep;
- (NSArray<NSDictionary *> *)savedDTCHistory;
- (NSArray<NSDictionary *> *)savedHVThermalHealthLogs;
- (void)obdLog:(NSString *)fmt, ...;
// Bounded timing diagnostics; do not change connection or polling behavior.
- (void)noteOBDAppTransition:(NSString *)destination;
- (void)noteOBDLifecycle:(NSString *)state;
- (void)integrateFallbackFuelForDistanceKm:(double)distanceKm speedKmh:(double)kmh dtSeconds:(double)dt;
- (void)updateRealConsumptionWithDistanceKm:(double)distanceKm;

@end
