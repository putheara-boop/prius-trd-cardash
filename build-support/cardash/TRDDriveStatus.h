#import <Foundation/Foundation.h>
#import <CoreLocation/CoreLocation.h>
#include <math.h>
// Pure presentation assessment. Never feeds simulated values into the trip model.
static NSDictionary *TRDDriveGPSStatus(CLLocation *fix,NSDate *now,CLAuthorizationStatus authorization,BOOL hadSpeed){
 BOOL denied=authorization==kCLAuthorizationStatusDenied||authorization==kCLAuthorizationStatusRestricted;
 double age=fix?[now timeIntervalSinceDate:fix.timestamp]:INFINITY;
 BOOL fresh=fix&&isfinite(age)&&fabs(age)<=12;
 BOOL accuracy=fresh&&isfinite(fix.horizontalAccuracy)&&fix.horizontalAccuracy>=0&&fix.horizontalAccuracy<=80;
 BOOL speed=accuracy&&isfinite(fix.speed)&&fix.speed>=0&&fix.speed<=250.0/3.6;
 BOOL valid=!denied&&(speed||(accuracy&&fix.speed<0));
 double dispSpeed=(speed&&fix.speed>=0)?(fix.speed*3.6):0.0;
 NSString *label=denied?@"GPS DISABLED · OPEN SETTINGS":valid?[NSString stringWithFormat:@"GPS LIVE · ±%.0f m",fix.horizontalAccuracy]:!fix?(hadSpeed?@"GPS LOST · WAITING FOR SIGNAL":@"GPS SEARCHING"):!fresh?@"GPS LOST · WAITING FOR SATELLITES":!accuracy?@"GPS WEAK · SEARCHING":@"GPS SEARCHING";
 NSMutableDictionary *result=[@{@"valid":@(valid),@"label":label,@"age":@(isfinite(age)?age:-1),@"kmh":@(dispSpeed)}mutableCopy];return result;
}
static NSString *TRDDriveTripText(double meters,double seconds,BOOL running,BOOL fresh){
 if(!isfinite(meters)||!isfinite(seconds)||meters<0||seconds<0)return @"TRIP · NO DATA";
 if(!running&&seconds<=0)return @"TRIP · TAP TO START";
 long long total=(long long)MIN(seconds,35999999);NSString *state=running?(fresh?@"LIVE":@"WAITING"):@"SAVED";
 return [NSString stringWithFormat:@"TRIP %.2f km · %02lld:%02lld:%02lld · %@",meters/1000,total/3600,(total/60)%60,total%60,state];
}
static inline BOOL TRDTripFixIsReliable(CLLocation *fix,NSDate *now){
 double age=fix?[now timeIntervalSinceDate:fix.timestamp]:INFINITY;
 return fix&&isfinite(age)&&fabs(age)<=10&&isfinite(fix.horizontalAccuracy)&&fix.horizontalAccuracy>=0&&fix.horizontalAccuracy<=50&&isfinite(fix.speed)&&fix.speed>=0;
}
