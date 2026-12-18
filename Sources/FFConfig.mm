#import "FFConfig.h"

#define CONFIG_PATH @"/var/mobile/Library/Preferences/com.napo.esp.re.plist"

@implementation FFConfig

+ (instancetype)shared {
    static FFConfig *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ 
        inst = [self new];
        [inst load];
    });
    return inst;
}

- (instancetype)init {
    if (self = [super init]) {
        [self resetDefaults];
    }
    return self;
}

- (void)resetDefaults {
    // ESP defaults
    _espEnabled = YES;
    _espBoxes = YES;
    _espHealth = YES;
    _espName = YES;
    _espDistance = YES;
    _espSnapline = NO;
    _espSkeleton = NO;
    _espTeammate = NO; // #139: hidden by default, prevents teammate/enemy swap flicker
    _espMaxDistance = 300.0f;
    
    // AIM defaults
    _aimEnabled = NO;
    _aimFov = 25.0f;   // #129 wider assist cone — 15° (or an old 5°
                       // save = 23px circle) only locked when the
                       // crosshair was already on target = "aimlock"
    _aimSmooth = 3.0f;
    _aimTeamCheck = YES;
    _aimBone = 0; // head
    // #136
    _aimAlwaysOn = NO;   // #141/#143 aim-when-shooting ONLY — always-on removed entirely
    _aimBumpCount = YES;
    _aimRotateDirFallback = YES;
    _aimDriveCamera = YES;
    _aimMaxTurnRate = 900.0f;
    _aimSnapDeg = 0.6f;
    _aimPitchSign = 0;   // 0 = tự dò, ±1 = ép cố định
    
    // MISC defaults
    _noRecoil = NO;
    _speedHack = NO;
    _speedMultiplier = 1.5f;
}

// ============================================================
// SAVE/LOAD (NSUserDefaults → plist)
// ============================================================

- (void)save {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    
    // ESP
    [ud setBool:_espEnabled forKey:@"espEnabled"];
    [ud setBool:_espBoxes forKey:@"espBoxes"];
    [ud setBool:_espHealth forKey:@"espHealth"];
    [ud setBool:_espName forKey:@"espName"];
    [ud setBool:_espDistance forKey:@"espDistance"];
    [ud setBool:_espSnapline forKey:@"espSnapline"];
    [ud setBool:_espSkeleton forKey:@"espSkeleton"];
    [ud setBool:_espTeammate forKey:@"espTeammate"]; // #139
    [ud setFloat:_espMaxDistance forKey:@"espMaxDistance"];
    
    // AIM
    [ud setBool:_aimEnabled forKey:@"aimEnabled"];
    [ud setFloat:_aimFov forKey:@"aimFov"];
    [ud setFloat:_aimSmooth forKey:@"aimSmooth"];
    [ud setBool:_aimTeamCheck forKey:@"aimTeamCheck"];
    [ud setInteger:_aimBone forKey:@"aimBone"];
    // #136
    [ud setBool:_aimBumpCount forKey:@"aimBumpCount"];
    [ud setBool:_aimRotateDirFallback forKey:@"aimRotateDirFallback"];
    [ud setBool:_aimDriveCamera forKey:@"aimDriveCamera"];
    [ud setFloat:_aimMaxTurnRate forKey:@"aimMaxTurnRate"];
    [ud setFloat:_aimSnapDeg forKey:@"aimSnapDeg"];
    [ud setInteger:_aimPitchSign forKey:@"aimPitchSign"];
    
    // MISC
    [ud setBool:_noRecoil forKey:@"noRecoil"];
    [ud setBool:_speedHack forKey:@"speedHack"];
    [ud setFloat:_speedMultiplier forKey:@"speedMultiplier"];
    
    [ud synchronize];
}

- (void)load {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    
    // ESP
    if ([ud objectForKey:@"espEnabled"]) _espEnabled = [ud boolForKey:@"espEnabled"];
    if ([ud objectForKey:@"espBoxes"]) _espBoxes = [ud boolForKey:@"espBoxes"];
    if ([ud objectForKey:@"espHealth"]) _espHealth = [ud boolForKey:@"espHealth"];
    if ([ud objectForKey:@"espName"]) _espName = [ud boolForKey:@"espName"];
    if ([ud objectForKey:@"espDistance"]) _espDistance = [ud boolForKey:@"espDistance"];
    if ([ud objectForKey:@"espSnapline"]) _espSnapline = [ud boolForKey:@"espSnapline"];
    if ([ud objectForKey:@"espSkeleton"]) _espSkeleton = [ud boolForKey:@"espSkeleton"];
    if ([ud objectForKey:@"espTeammate"]) _espTeammate = [ud boolForKey:@"espTeammate"]; // #139
    if ([ud objectForKey:@"espMaxDistance"]) _espMaxDistance = [ud floatForKey:@"espMaxDistance"];
    
    // AIM
    if ([ud objectForKey:@"aimEnabled"]) _aimEnabled = [ud boolForKey:@"aimEnabled"];
    if ([ud objectForKey:@"aimFov"]) _aimFov = [ud floatForKey:@"aimFov"];
    if (_aimFov < 10.f) _aimFov = 25.f;   // #129 migrate too-tight saves
    if ([ud objectForKey:@"aimSmooth"]) _aimSmooth = [ud floatForKey:@"aimSmooth"];
    if ([ud objectForKey:@"aimTeamCheck"]) _aimTeamCheck = [ud boolForKey:@"aimTeamCheck"];
    if ([ud objectForKey:@"aimBone"]) _aimBone = [ud integerForKey:@"aimBone"];
    // #136
    (void)[ud boolForKey:@"aimAlwaysOn"];   // #143 legacy key IGNORED — always-on is off in this build
    _aimAlwaysOn = NO;
    if ([ud objectForKey:@"aimBumpCount"]) _aimBumpCount = [ud boolForKey:@"aimBumpCount"];
    if ([ud objectForKey:@"aimRotateDirFallback"])
        _aimRotateDirFallback = [ud boolForKey:@"aimRotateDirFallback"];
    if ([ud objectForKey:@"aimDriveCamera"])
        _aimDriveCamera = [ud boolForKey:@"aimDriveCamera"];
    if ([ud objectForKey:@"aimMaxTurnRate"]) _aimMaxTurnRate = [ud floatForKey:@"aimMaxTurnRate"];
    if ([ud objectForKey:@"aimSnapDeg"]) _aimSnapDeg = [ud floatForKey:@"aimSnapDeg"];
    if ([ud objectForKey:@"aimPitchSign"]) _aimPitchSign = [ud integerForKey:@"aimPitchSign"];
    
    // MISC
    if ([ud objectForKey:@"noRecoil"]) _noRecoil = [ud boolForKey:@"noRecoil"];
    if ([ud objectForKey:@"speedHack"]) _speedHack = [ud boolForKey:@"speedHack"];
    if ([ud objectForKey:@"speedMultiplier"]) _speedMultiplier = [ud floatForKey:@"speedMultiplier"];
}

@end
