/*
**	Command & Conquer Generals Zero Hour(tm)
**	Copyright 2025 Electronic Arts Inc.
**
**	This program is free software: you can redistribute it and/or modify
**	it under the terms of the GNU General Public License as published by
**	the Free Software Foundation, either version 3 of the License, or
**	(at your option) any later version.
**
**	This program is distributed in the hope that it will be useful,
**	but WITHOUT ANY WARRANTY; without even the implied warranty of
**	MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
**	GNU General Public License for more details.
**
**	You should have received a copy of the GNU General Public License
**	along with this program.  If not, see <http://www.gnu.org/licenses/>.
*/

// GeneralsX @feature iOS launcher 06/12/2026 (Ahmed Hasanen)
//
// Native launcher shown before the engine starts: game data check (built into the app or
// copied with the Files app), game + launcher language with built-in language packs,
// GeneralsOnline sign-in / sign-up and credits. See IOSLauncher.h.

#import <UIKit/UIKit.h>
#import <CommonCrypto/CommonDigest.h>
#include <stdlib.h>
#include <signal.h>
#include <unistd.h>
#include <execinfo.h>
#include <exception>
#include <atomic>
#include <thread>
#include <chrono>
#include <pthread.h>
#include <time.h>
#include <fcntl.h>
#include <string>
#include <sys/socket.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include "IOSLauncher.h"
#include "IOSLauncherStrings.h"

// ---------------------------------------------------------------------------------------------
// Crash recorder
// ---------------------------------------------------------------------------------------------
static int s_gxCrashFd = -1;

static void GXCrashWrite(const char *text)
{
	if (s_gxCrashFd >= 0 && text != nullptr) {
		write(s_gxCrashFd, text, strlen(text));
	}
}

static void GXCrashBacktrace(void)
{
	void *frames[96];
	int n = backtrace(frames, 96);
	if (s_gxCrashFd >= 0) {
		backtrace_symbols_fd(frames, n, s_gxCrashFd);
	}
}

static void GXSignalHandler(int sig)
{
	// async-signal-safe only: write(), backtrace(), backtrace_symbols_fd()
	char line[96];
	const char *name = sig == SIGSEGV ? "SIGSEGV" : sig == SIGBUS ? "SIGBUS" : sig == SIGABRT ? "SIGABRT"
	                 : sig == SIGILL ? "SIGILL" : sig == SIGFPE ? "SIGFPE" : sig == SIGTRAP ? "SIGTRAP" : "signal";
	snprintf(line, sizeof(line), "\nFATAL: crashed with %s (%d). Call stack:\n", name, sig);
	GXCrashWrite(line);
	GXCrashBacktrace();
	GXCrashWrite("FATAL: end of call stack\n");
	signal(sig, SIG_DFL);
	raise(sig);
}

static void GXObjCExceptionHandler(NSException *e)
{
	NSString *msg = [NSString stringWithFormat:@"\nFATAL: uncaught Objective-C exception %@: %@\n%@\n",
	                 e.name, e.reason, [e.callStackSymbols componentsJoinedByString:@"\n"]];
	GXCrashWrite(msg.UTF8String);
}

static void GXTerminateHandler(void)
{
	GXCrashWrite("\nFATAL: std::terminate (uncaught C++ exception). Call stack:\n");
	GXCrashBacktrace();
	signal(SIGABRT, SIG_DFL);
	abort();
}

// GeneralsX @feature iOS port 08/12/2026 Stall watchdog. A freeze leaves nothing in the log -- the game
// loop simply stops. The loop ticks GX_IOSWatchdogTick() from SDL3GameEngine::serviceWindowsOS() (the
// load screen pumps it too); a background thread notices when the ticks stop for 8 seconds and
// signals the main thread, whose handler writes the main thread's call stack into the log. At most
// three stacks per stall (8 s, 28 s, 48 s), so a long freeze still says where it is stuck.
static std::atomic<int64_t> s_gxWatchdogLastTickMs{0};
static pthread_t s_gxWatchdogMainThread;
static std::atomic<bool> s_gxWatchdogStarted{false};

static int64_t GXNowMs(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void GXWatchdogSignalHandler(int)
{
	char line[128];
	const int64_t stalled = GXNowMs() - s_gxWatchdogLastTickMs.load();
	snprintf(line, sizeof(line), "\n[watchdog] game loop stalled for %lld ms. Main thread call stack:\n", (long long)stalled);
	GXCrashWrite(line);
	GXCrashBacktrace();
	GXCrashWrite("[watchdog] end of call stack\n");
}

extern "C" void GX_IOSWatchdogTick(void)
{
	s_gxWatchdogLastTickMs.store(GXNowMs());
	bool expected = false;
	if (!s_gxWatchdogStarted.compare_exchange_strong(expected, true))
		return;
	s_gxWatchdogMainThread = pthread_self();
	signal(SIGUSR2, GXWatchdogSignalHandler);
	std::thread([]() {
		int64_t reportedForTick = -1;
		int reports = 0;
		for (;;) {
			std::this_thread::sleep_for(std::chrono::seconds(1));
			if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground)
				continue;
			const int64_t last = s_gxWatchdogLastTickMs.load();
			const int64_t stalled = GXNowMs() - last;
			if (last != reportedForTick) {
				reportedForTick = last;
				reports = 0;
			}
			if (reports < 3 && stalled >= 8000 + 20000LL * reports) {
				++reports;
				pthread_kill(s_gxWatchdogMainThread, SIGUSR2);
			}
		}
	}).detach();
	GXCrashWrite("INFO: stall watchdog running\n");
}

void GX_InstallIOSCrashHandler(int logFd)
{
	s_gxCrashFd = logFd;
	const int sigs[] = { SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGFPE, SIGTRAP };
	for (int sig : sigs) {
		signal(sig, GXSignalHandler);
	}
	NSSetUncaughtExceptionHandler(&GXObjCExceptionHandler);
	std::set_terminate(GXTerminateHandler);
	GXCrashWrite("INFO: crash recorder installed\n");
}

// ---------------------------------------------------------------------------------------------
// Constants (mirroring GeneralsOnlineSession.java / GeneralsOnlineActivity.java / SetupActivity)
// ---------------------------------------------------------------------------------------------
static NSString *const kAPIBase      = @"https://api.playgenerals.online/env/prod/contract/1/";
static NSString *const kAPIBaseAlt   = @"https://api-ru.playgenerals.online/env/prod/contract/1/";
static NSString *const kLoginURLFmt  = @"https://www.playgenerals.online/login/?gamecode=%@";
static NSString *const kClientId     = @"gen_online_30hz";
static NSString *const kSessionMarker = @"generalsonline_session.txt";

static NSString *const kDeveloperName = @"Ahmed Hasanen";
static NSString *const kTelegramURL   = @"https://t.me/hmdev";
static NSString *const kSiteURL       = @"https://ipafire.com";

static NSString *const kPrefInstallId = @"gx_install_id";
static NSString *const kPrefGameLang  = @"gx_game_text_language";
static NSString *const kPrefCommunityPatch = @"gx_community_patch_enabled";

// GeneralsX @feature iOS Community Patch 07/12/2026 (Ahmed Hasanen)
// TheSuperHackers' Community Patch 2 (GeneralsGamePatch2), the same 500_900_CommunityPatch_CoreINI.big
// the GeneralsOnline PC client mounts by default. The IPA carries it in <bundle>/Patches; the engine
// mounts it from <user data>/GeneralsOnlineGameData/ unless gx_no_community_patch.txt sits in the
// user data folder (ArchiveFileSystem.cpp). The launcher switch only places / removes those files.
static NSString *const kCommunityPatchFile = @"500_900_CommunityPatch_CoreINI.big";

static NSString *GXUserDataDir(void)
{
	return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/GeneralsX/GeneralsZH"];
}

static NSString *GXBundledCommunityPatch(void)
{
	NSString *p = [[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Patches"]
	               stringByAppendingPathComponent:kCommunityPatchFile];
	return [[NSFileManager defaultManager] fileExistsAtPath:p] ? p : nil;
}

static BOOL GXCommunityPatchEnabled(void)
{
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	return [d objectForKey:kPrefCommunityPatch] == nil ? YES : [d boolForKey:kPrefCommunityPatch];  // on by default, as on PC
}

static void GXApplyCommunityPatch(BOOL enabled)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *userData = GXUserDataDir();
	NSString *marker = [userData stringByAppendingPathComponent:@"gx_no_community_patch.txt"];
	NSString *dir = [userData stringByAppendingPathComponent:@"GeneralsOnlineGameData"];
	NSString *installed = [dir stringByAppendingPathComponent:kCommunityPatchFile];
	[fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
	NSString *bundled = GXBundledCommunityPatch();
	if (!enabled || bundled == nil) {
		[@"Community Patch switched off in the iOS launcher.\n" writeToFile:marker atomically:YES encoding:NSUTF8StringEncoding error:nil];
		fprintf(stderr, "INFO: iOS launcher: community patch off%s\n", bundled == nil ? " (not in the app)" : "");
		return;
	}
	[fm removeItemAtPath:marker error:nil];
	// Copy (12 MB, once): refresh whenever the app carries a different build of the patch.
	unsigned long long have = [[fm attributesOfItemAtPath:installed error:nil] fileSize];
	unsigned long long want = [[fm attributesOfItemAtPath:bundled error:nil] fileSize];
	BOOL same = have == want && [fm contentsEqualAtPath:installed andPath:bundled];
	if (!same) {
		[fm removeItemAtPath:installed error:nil];
		NSError *err = nil;
		[fm copyItemAtPath:bundled toPath:installed error:&err];
		fprintf(stderr, "INFO: iOS launcher: community patch installed%s%s\n", err ? " FAILED: " : "",
		        err ? err.localizedDescription.UTF8String : "");
	} else {
		fprintf(stderr, "INFO: iOS launcher: community patch on\n");
	}
}

static const NSTimeInterval kPollInterval = 1.0;
static const int kPollMaxAttempts = 180;   // ~3 minutes, as on Android

// ---------------------------------------------------------------------------------------------
// Paths / identity
// ---------------------------------------------------------------------------------------------
const char *GX_IOSOnlineStorageDir(void)
{
	static char s_dir[1024] = {0};
	if (s_dir[0] == '\0') {
		NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];
		[[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
		strlcpy(s_dir, dir.fileSystemRepresentation, sizeof(s_dir));
	}
	return s_dir;
}

static NSString *GXDocumentsDir(void)
{
	return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
}

static NSString *GXMarkerPath(void)
{
	return [[NSString stringWithUTF8String:GX_IOSOnlineStorageDir()] stringByAppendingPathComponent:kSessionMarker];
}

static NSString *GXInstallId(void)
{
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	NSString *idv = [d stringForKey:kPrefInstallId];
	if (idv.length == 0) {
		idv = [NSUUID UUID].UUIDString.lowercaseString;
		[d setObject:idv forKey:kPrefInstallId];
	}
	return idv;
}

static NSData *GXSha256(NSString *s)
{
	NSData *in = [s dataUsingEncoding:NSUTF8StringEncoding];
	unsigned char out[CC_SHA256_DIGEST_LENGTH];
	CC_SHA256(in.bytes, (CC_LONG)in.length, out);
	return [NSData dataWithBytes:out length:sizeof(out)];
}

// Locally-administered stand-in, derived from the install id (NetworkDiagnostics.syntheticMac).
static NSString *GXSyntheticMac(void)
{
	const unsigned char *d = (const unsigned char *)[GXSha256([GXInstallId() stringByAppendingString:@"|mac"]) bytes];
	return [NSString stringWithFormat:@"%02X:%02X:%02X:%02X:%02X:%02X", (d[0] & 0xFE) | 0x02, d[1], d[2], d[3], d[4], d[5]];
}

static NSString *GXSyntheticVolumeSerial(void)
{
	const unsigned char *d = (const unsigned char *)[GXSha256([GXInstallId() stringByAppendingString:@"|vol"]) bytes];
	return [NSString stringWithFormat:@"%02X%02X%02X%02X", d[0], d[1], d[2], d[3]];
}

static NSMutableDictionary *GXIdentityBody(void)
{
	return [@{ @"machine_guid": GXInstallId(), @"mac_addr": GXSyntheticMac(),
	           @"vol_serial": GXSyntheticVolumeSerial(), @"exe_crc": @0, @"ini_crc": @0 } mutableCopy];
}

// ---------------------------------------------------------------------------------------------
// Session marker (key=value file read by GeneralsOnline_AndroidGlue.cpp)
// ---------------------------------------------------------------------------------------------
static NSDictionary<NSString *, NSString *> *GXReadMarker(void)
{
	NSString *text = [NSString stringWithContentsOfFile:GXMarkerPath() encoding:NSUTF8StringEncoding error:nil];
	NSMutableDictionary *m = [NSMutableDictionary dictionary];
	for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
		NSRange eq = [line rangeOfString:@"="];
		if (eq.location == NSNotFound) continue;
		m[[line substringToIndex:eq.location]] = [line substringFromIndex:eq.location + 1];
	}
	return m;
}

// JSON from the server may carry null (NSNull) or numbers where strings are expected; sending
// -length / -intValue to NSNull throws. Read every field through these.
static NSString *GXJStr(NSDictionary *json, NSString *key)
{
	id v = [json isKindOfClass:NSDictionary.class] ? json[key] : nil;
	if ([v isKindOfClass:NSString.class]) return v;
	if ([v isKindOfClass:NSNumber.class]) return [v stringValue];
	return @"";
}

static long long GXJInt(NSDictionary *json, NSString *key, long long fallback)
{
	id v = [json isKindOfClass:NSDictionary.class] ? json[key] : nil;
	if ([v isKindOfClass:NSNumber.class] || [v isKindOfClass:NSString.class]) return [v longLongValue];
	return fallback;
}

static BOOL GXJBool(NSDictionary *json, NSString *key)
{
	id v = [json isKindOfClass:NSDictionary.class] ? json[key] : nil;
	return ([v isKindOfClass:NSNumber.class] || [v isKindOfClass:NSString.class]) && [v boolValue];
}

static void GXWriteMarker(NSDictionary *json)
{
	NSMutableString *s = [NSMutableString string];
	[s appendFormat:@"session_token=%@\n", GXJStr(json, @"session_token")];
	[s appendFormat:@"user_id=%@\n", @(GXJInt(json, @"user_id", -1))];
	[s appendFormat:@"display_name=%@\n", GXJStr(json, @"display_name")];
	[s appendFormat:@"ws_uri=%@\n", GXJStr(json, @"ws_uri")];
	[s appendFormat:@"machine_guid=%@\n", GXInstallId()];
	[s appendFormat:@"mac_addr=%@\n", GXSyntheticMac()];
	[s appendFormat:@"vol_serial=%@\n", GXSyntheticVolumeSerial()];
	NSString *refresh = GXJStr(json, @"refresh_token");
	if (refresh.length > 0) {
		[s appendFormat:@"refresh_token=%@\n", refresh];
	}
	[s writeToFile:GXMarkerPath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

// ---------------------------------------------------------------------------------------------
// Game data + languages
// ---------------------------------------------------------------------------------------------
// Never hand NSFileManager a nil path: on a fresh install (no game data yet) folders like
// Documents/data do not exist, and listing a nil path throws -- that killed the launcher on
// first start. Missing or unreadable folders simply list as empty.
static NSArray<NSString *> *GXListDir(NSString *dir)
{
	if (dir.length == 0) return @[];
	BOOL isDir = NO;
	if (![[NSFileManager defaultManager] fileExistsAtPath:dir isDirectory:&isDir] || !isDir) return @[];
	NSArray *entries = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
	return entries ?: @[];
}

static NSString *GXFindCaseInsensitive(NSString *dir, NSString *name)
{
	for (NSString *entry in GXListDir(dir)) {
		if ([entry caseInsensitiveCompare:name] == NSOrderedSame) {
			return [dir stringByAppendingPathComponent:entry];
		}
	}
	return nil;
}

static BOOL GXDirHasGameData(NSString *dir)
{
	return GXFindCaseInsensitive(dir, @"INIZH.big") != nil
	    && GXFindCaseInsensitive(dir, @"WindowZH.big") != nil;
}

// Game data packed into the IPA itself (Payload/GeneralsXZH.app/GameData). Same rule as
// SDL3Main.cpp: the folder always exists (it ships empty), it only counts once it holds data.
static NSString *GXBundleGameDataDir(void)
{
	return [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"GameData"];
}

static BOOL GXBundleHasGameData(void)
{
	return GXDirHasGameData(GXBundleGameDataDir());
}

// Where the engine will read the game from: built-in data wins, else Documents (Files app).
static NSString *GXActiveDataDir(void)
{
	return GXBundleHasGameData() ? GXBundleGameDataDir() : GXDocumentsDir();
}

static BOOL GXHasGameData(void)
{
	return GXDirHasGameData(GXActiveDataDir());
}

// Language packs shipped inside the IPA: <bundle>/Languages/<language>/generals.str
static NSString *GXBundleLanguagesDir(void)
{
	return [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Languages"];
}

// The .str file for a language: a pack the player placed in Documents/data (Files app)
// first (newer), else the one built into the app. nil when neither exists.
static NSString *GXPackPath(NSString *token)
{
	if (token.length == 0) return nil;
	NSString *docsData = GXFindCaseInsensitive(GXDocumentsDir(), @"data");
	NSString *dl = GXFindCaseInsensitive(GXFindCaseInsensitive(docsData, token), @"generals.str");
	if (dl != nil) return dl;
	return GXFindCaseInsensitive(GXFindCaseInsensitive(GXBundleLanguagesDir(), token), @"generals.str");
}

static NSString *GXLanguageDisplayName(NSString *token)
{
	static NSDictionary *names;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		names = @{ @"english": @"English", @"german": @"Deutsch", @"french": @"Français",
		           @"spanish": @"Español", @"italian": @"Italiano", @"polish": @"Polski",
		           @"brazilian": @"Português (BR)", @"russian": @"Русский", @"korean": @"한국어",
		           @"chinese": @"中文", @"ukrainian": @"Українська", @"interslavic": @"Medžuslovjansky",
		           @"arabic": @"العربية", @"persian": @"فارسی", @"indonesian": @"Bahasa Indonesia" };
	});
	NSString *n = names[token];
	return n ?: token.capitalizedString;
}

// Languages the game can show right now: official <Lang>ZH.big archives in the game data,
// the packs built into the app, and packs placed in Documents/data/<lang>/generals.str.
static NSArray<NSString *> *GXInstalledLanguages(void)
{
	NSMutableOrderedSet *found = [NSMutableOrderedSet orderedSet];
	for (NSString *entry in GXListDir(GXActiveDataDir())) {
		NSString *lower = entry.lowercaseString;
		if ([lower hasSuffix:@"zh.big"] && lower.length > 6) {
			NSString *token = [lower substringToIndex:lower.length - 6];
			static NSSet *official;
			static dispatch_once_t once;
			dispatch_once(&once, ^{
				official = [NSSet setWithArray:@[ @"english", @"german", @"french", @"spanish", @"italian",
				                                  @"polish", @"brazilian", @"korean", @"chinese", @"russian" ]];
			});
			if ([official containsObject:token]) [found addObject:token];
		}
	}
	NSMutableArray *packs = [NSMutableArray array];
	for (NSString *dir in @[ GXBundleLanguagesDir(), GXFindCaseInsensitive(GXDocumentsDir(), @"data") ?: @"" ]) {
		for (NSString *sub in GXListDir(dir)) {
			NSString *token = sub.lowercaseString;
			if (![found containsObject:token] && ![packs containsObject:token] && GXPackPath(token) != nil) {
				[packs addObject:token];
			}
		}
	}
	[packs sortUsingSelector:@selector(compare:)];
	[found addObjectsFromArray:packs];
	return found.array;
}

// ---------------------------------------------------------------------------------------------
// HTTP (primary endpoint, then the alternate one the native client also knows about)
// ---------------------------------------------------------------------------------------------
typedef void (^GXJSONHandler)(NSInteger httpStatus, NSDictionary *json, NSString *error);

static void GXPostJSONTo(NSArray<NSString *> *bases, NSUInteger idx, NSString *endpoint, NSDictionary *body,
                         NSString *bearer, NSString *prevError, GXJSONHandler done)
{
	if (idx >= bases.count) {
		dispatch_async(dispatch_get_main_queue(), ^{ done(-1, nil, prevError ?: @"network error"); });
		return;
	}
	NSURL *url = [NSURL URLWithString:[bases[idx] stringByAppendingString:endpoint]];
	NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
	req.HTTPMethod = @"POST";
	req.timeoutInterval = 10;
	[req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
	if (bearer.length) [req setValue:[@"Bearer " stringByAppendingString:bearer] forHTTPHeaderField:@"Authorization"];
	req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
	[[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
		NSInteger status = [resp isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)resp).statusCode : -1;
		id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
		if (err != nil || ![json isKindOfClass:NSDictionary.class]) {
			NSString *e = [NSString stringWithFormat:@"%@: %@", url.host,
			               err ? err.localizedDescription : [NSString stringWithFormat:@"HTTP %ld", (long)status]];
			GXPostJSONTo(bases, idx + 1, endpoint, body, bearer, e, done);
			return;
		}
		dispatch_async(dispatch_get_main_queue(), ^{ done(status, json, nil); });
	}] resume];
}

static void GXPostJSON(NSString *endpoint, NSDictionary *body, NSString *bearer, GXJSONHandler done)
{
	GXPostJSONTo(@[ kAPIBase, kAPIBaseAlt ], 0, endpoint, body, bearer, nil, done);
}

static void GXOpenURL(NSString *s)
{
	[UIApplication.sharedApplication openURL:[NSURL URLWithString:s] options:@{} completionHandler:nil];
}

// ---------------------------------------------------------------------------------------------
// Launcher texts: the launcher speaks the game language the player picked (IOSLauncherStrings.h)
// ---------------------------------------------------------------------------------------------
static NSString *GXCurrentLanguageToken(void)
{
	NSString *t = [NSUserDefaults.standardUserDefaults stringForKey:kPrefGameLang];
	return t.length ? t : @"english";
}

static NSString *GXL(NSString *key)
{
	NSDictionary *table = GXLauncherStringTable();
	NSString *s = table[GXCurrentLanguageToken()][key];
	if (s == nil) s = table[@"english"][key];
	return s ?: key;
}

// ---------------------------------------------------------------------------------------------
// Launcher view controller
// ---------------------------------------------------------------------------------------------
@interface GXLauncherViewController : UIViewController
@property (nonatomic) BOOL finished;
@end

@implementation GXLauncherViewController {
	UIScrollView *_scroll;
	UIStackView *_stack;
	UILabel *_dataStatus;
	UILabel *_langStatus;
	UILabel *_onlineStatus;
	UIButton *_playButton;
	UIButton *_signInButton;
	UIButton *_signOutButton;
	NSTimer *_pollTimer;
	NSString *_loginCode;
	NSString *_onlineMessage;   // transient sign-in progress / error text, nil when idle
	int _pollAttempt;
	BOOL _rtl;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }

// --- small UI helpers --------------------------------------------------------------------------
- (UISemanticContentAttribute)semantic
{
	return _rtl ? UISemanticContentAttributeForceRightToLeft : UISemanticContentAttributeForceLeftToRight;
}

- (UILabel *)labelWithText:(NSString *)t size:(CGFloat)size weight:(UIFontWeight)w color:(UIColor *)c
{
	UILabel *l = [UILabel new];
	l.text = t;
	l.font = [UIFont systemFontOfSize:size weight:w];
	l.textColor = c;
	l.numberOfLines = 0;
	l.semanticContentAttribute = [self semantic];
	l.textAlignment = _rtl ? NSTextAlignmentRight : NSTextAlignmentLeft;
	return l;
}

- (UIButton *)buttonWithTitle:(NSString *)title filled:(BOOL)filled action:(SEL)sel
{
	UIButtonConfiguration *cfg = filled ? [UIButtonConfiguration filledButtonConfiguration]
	                                    : [UIButtonConfiguration tintedButtonConfiguration];
	cfg.title = title;
	cfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
	cfg.baseBackgroundColor = filled ? [UIColor colorWithRed:0.85 green:0.55 blue:0.12 alpha:1] : nil;
	UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
	b.tintColor = [UIColor colorWithRed:0.95 green:0.65 blue:0.2 alpha:1];
	b.semanticContentAttribute = [self semantic];
	[b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
	return b;
}

- (UIStackView *)rowWith:(NSArray<UIView *> *)views
{
	UIStackView *r = [[UIStackView alloc] initWithArrangedSubviews:views];
	r.axis = UILayoutConstraintAxisHorizontal;
	r.spacing = 10;
	r.distribution = UIStackViewDistributionFillEqually;
	r.semanticContentAttribute = [self semantic];
	return r;
}

- (UIView *)cardWithTitle:(NSString *)title views:(NSArray<UIView *> *)views
{
	UIStackView *inner = [[UIStackView alloc] initWithArrangedSubviews:
		[@[ [self labelWithText:title size:17 weight:UIFontWeightBold color:UIColor.whiteColor] ] arrayByAddingObjectsFromArray:views]];
	inner.axis = UILayoutConstraintAxisVertical;
	inner.spacing = 10;
	inner.semanticContentAttribute = [self semantic];
	inner.translatesAutoresizingMaskIntoConstraints = NO;
	UIView *card = [UIView new];
	card.backgroundColor = [UIColor colorWithWhite:1 alpha:0.07];
	card.layer.cornerRadius = 14;
	card.semanticContentAttribute = [self semantic];
	[card addSubview:inner];
	[NSLayoutConstraint activateConstraints:@[
		[inner.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
		[inner.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
		[inner.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
		[inner.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
	]];
	return card;
}

// --- layout ------------------------------------------------------------------------------------
- (void)viewDidLoad
{
	[super viewDidLoad];
	self.view.backgroundColor = [UIColor colorWithRed:0.07 green:0.08 blue:0.10 alpha:1];
	self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

	_scroll = [UIScrollView new];
	_scroll.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:_scroll];
	UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
	[NSLayoutConstraint activateConstraints:@[
		[_scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
		[_scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
		[_scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
		[_scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
	]];

	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(onBecameActive)
	                                           name:UIApplicationDidBecomeActiveNotification object:nil];
	[self buildUI];
	[self refreshSessionSilently];
}

// Builds every view in the current language; called again whenever the language changes.
- (void)buildUI
{
	_rtl = GXLanguageIsRTL(GXCurrentLanguageToken());
	self.view.semanticContentAttribute = [self semantic];
	_scroll.semanticContentAttribute = [self semantic];
	[_stack removeFromSuperview];

	_stack = [UIStackView new];
	_stack.axis = UILayoutConstraintAxisVertical;
	_stack.spacing = 14;
	_stack.semanticContentAttribute = [self semantic];
	_stack.translatesAutoresizingMaskIntoConstraints = NO;
	[_scroll addSubview:_stack];
	[NSLayoutConstraint activateConstraints:@[
		[_stack.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor constant:18],
		[_stack.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor constant:-18],
		[_stack.leadingAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.leadingAnchor constant:24],
		[_stack.trailingAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.trailingAnchor constant:-24],
	]];

	// Header
	[_stack addArrangedSubview:[self labelWithText:@"GENERALS: ZERO HOUR" size:28 weight:UIFontWeightHeavy
	                                        color:[UIColor colorWithRed:0.95 green:0.65 blue:0.2 alpha:1]]];
	[_stack addArrangedSubview:[self labelWithText:[NSString stringWithFormat:GXL(@"subtitle"), kDeveloperName]
	                                          size:14 weight:UIFontWeightMedium color:[UIColor colorWithWhite:0.75 alpha:1]]];

	// Play
	_playButton = [self buttonWithTitle:GXL(@"play") filled:YES action:@selector(onPlay)];
	[_playButton.heightAnchor constraintEqualToConstant:54].active = YES;
	[_stack addArrangedSubview:_playButton];

	// Game data
	_dataStatus = [self labelWithText:@"" size:15 weight:UIFontWeightRegular color:UIColor.lightGrayColor];
	[_stack addArrangedSubview:[self cardWithTitle:GXL(@"data_title") views:@[
		_dataStatus,
		[self rowWith:@[ [self buttonWithTitle:GXL(@"check_again") filled:NO action:@selector(refreshAll)],
		                 [self buttonWithTitle:GXL(@"open_files") filled:NO action:@selector(onOpenFiles)] ]],
	]]];

	// Language (game text + this launcher)
	_langStatus = [self labelWithText:@"" size:15 weight:UIFontWeightRegular color:UIColor.lightGrayColor];
	[_stack addArrangedSubview:[self cardWithTitle:GXL(@"lang_title") views:@[
		_langStatus,
		[self buttonWithTitle:GXL(@"change_lang") filled:NO action:@selector(onChangeLanguage)],
	]]];

	// Community Patch 2 (TheSuperHackers): on/off
	if (GXBundledCommunityPatch() != nil) {
		UISwitch *patchSwitch = [UISwitch new];
		patchSwitch.on = GXCommunityPatchEnabled();
		patchSwitch.onTintColor = [UIColor colorWithRed:0.85 green:0.55 blue:0.12 alpha:1];
		[patchSwitch addTarget:self action:@selector(onPatchSwitch:) forControlEvents:UIControlEventValueChanged];
		UILabel *switchLabel = [self labelWithText:GXL(@"patch_switch") size:15 weight:UIFontWeightSemibold color:UIColor.whiteColor];
		UIStackView *switchRow = [[UIStackView alloc] initWithArrangedSubviews:@[ switchLabel, patchSwitch ]];
		switchRow.axis = UILayoutConstraintAxisHorizontal;
		switchRow.alignment = UIStackViewAlignmentCenter;
		switchRow.spacing = 10;
		switchRow.semanticContentAttribute = [self semantic];
		[_stack addArrangedSubview:[self cardWithTitle:GXL(@"patch_title") views:@[
			switchRow,
			[self labelWithText:GXL(@"patch_desc") size:13 weight:UIFontWeightRegular color:UIColor.lightGrayColor],
		]]];
	}

	// GeneralsOnline
	_onlineStatus = [self labelWithText:@"" size:15 weight:UIFontWeightRegular color:UIColor.lightGrayColor];
	_signInButton = [self buttonWithTitle:GXL(@"sign_in") filled:NO action:@selector(onSignIn)];
	_signOutButton = [self buttonWithTitle:GXL(@"sign_out") filled:NO action:@selector(onSignOut)];
	[_stack addArrangedSubview:[self cardWithTitle:GXL(@"online_title") views:@[
		_onlineStatus,
		[self rowWith:@[ _signInButton, _signOutButton ]],
	]]];

	// About / credits
	UILabel *dev = [self labelWithText:[NSString stringWithFormat:@"%@\n© %@", [NSString stringWithFormat:GXL(@"developer"), kDeveloperName], kDeveloperName]
	                              size:15 weight:UIFontWeightSemibold color:UIColor.whiteColor];
	[_stack addArrangedSubview:[self cardWithTitle:GXL(@"about_title") views:@[
		dev,
		[self rowWith:@[ [self buttonWithTitle:@"Telegram @hmdev" filled:NO action:@selector(onTelegram)],
		                 [self buttonWithTitle:@"ipafire.com — Fire Store" filled:NO action:@selector(onSite)] ]],
		[self labelWithText:GXL(@"about_text") size:12 weight:UIFontWeightRegular color:UIColor.grayColor],
	]]];

	[self refreshAll];
}

- (void)dealloc
{
	[NSNotificationCenter.defaultCenter removeObserver:self];
	[_pollTimer invalidate];
}

// --- state -------------------------------------------------------------------------------------
- (void)refreshAll
{
	BOOL hasData = GXHasGameData();
	_playButton.enabled = hasData;
	_dataStatus.text = hasData ? (GXBundleHasGameData() ? GXL(@"data_builtin") : GXL(@"data_files")) : GXL(@"data_missing");
	_dataStatus.textColor = hasData ? [UIColor colorWithRed:0.5 green:0.85 blue:0.5 alpha:1] : [UIColor colorWithRed:1 green:0.75 blue:0.4 alpha:1];

	NSString *token = [NSUserDefaults.standardUserDefaults stringForKey:kPrefGameLang];
	NSArray *installed = GXInstalledLanguages();
	NSString *current = token.length == 0 ? GXL(@"default_lang") : GXLanguageDisplayName(token);
	if (token.length > 0 && ![token isEqualToString:@"english"] && ![installed containsObject:token]) {
		current = [NSString stringWithFormat:@"%@ %@", current, GXL(@"lang_missing")];
	}
	_langStatus.text = [NSString stringWithFormat:@"%@\n%@", [NSString stringWithFormat:GXL(@"lang_current"), current],
	                    [NSString stringWithFormat:GXL(@"lang_installed"), installed.count ? [self joinedNames:installed] : @"—"]];
	[self refreshOnlineStatus];
}

- (NSString *)joinedNames:(NSArray<NSString *> *)tokens
{
	NSMutableArray *n = [NSMutableArray array];
	for (NSString *t in tokens) [n addObject:GXLanguageDisplayName(t)];
	return [n componentsJoinedByString:@", "];
}

- (void)refreshOnlineStatus
{
	NSDictionary *m = GXReadMarker();
	NSString *name = m[@"display_name"];
	BOOL signedIn = [m[@"session_token"] length] > 0 || [m[@"refresh_token"] length] > 0;
	_signOutButton.hidden = !signedIn;
	_signInButton.enabled = (_pollTimer == nil);
	if (_onlineMessage != nil) {
		_onlineStatus.text = _onlineMessage;
		return;
	}
	_onlineStatus.text = signedIn ? [NSString stringWithFormat:GXL(@"signed_in"), name.length ? name : @"Commander"]
	                              : GXL(@"not_signed_in");
}

- (void)setOnlineMessage:(NSString *)message
{
	_onlineMessage = message;
	[self refreshOnlineStatus];
}

- (void)onBecameActive
{
	[self refreshAll];
}

// --- actions -----------------------------------------------------------------------------------
- (void)onPlay
{
	if (!GXHasGameData()) {
		[self refreshAll];
		return;
	}
	// Same rule as the Android launcher (applyGameLanguageOverride): default means English,
	// spelled out; a chosen language must actually be installed or the UI would have no text.
	NSString *token = [NSUserDefaults.standardUserDefaults stringForKey:kPrefGameLang];
	if (token.length == 0 || ![GXInstalledLanguages() containsObject:token]) token = @"english";
	// Text language only: the string table reads it, while header templates / fonts / menu
	// artwork stay on the installed SKU. A pack (built into the app, or placed in Documents/data) is handed
	// to the engine by absolute path (GameText.cpp, GENERALSX_TEXT_FILE): the bundle is outside
	// the game folder and read-only, so it cannot sit at the usual data/<lang>/generals.str.
	setenv("GENERALSX_TEXT_LANGUAGE", token.UTF8String, 1);
	NSString *pack = GXPackPath(token);
	if (pack != nil) {
		setenv("GENERALSX_TEXT_FILE", pack.fileSystemRepresentation, 1);
	} else {
		unsetenv("GENERALSX_TEXT_FILE");
	}
	GXApplyCommunityPatch(GXCommunityPatchEnabled());
	[_pollTimer invalidate];
	_pollTimer = nil;
	self.finished = YES;
}

- (void)onPatchSwitch:(UISwitch *)sender
{
	[NSUserDefaults.standardUserDefaults setBool:sender.on forKey:kPrefCommunityPatch];
}

- (void)onOpenFiles
{
	// shareddocuments:// opens the Files app at this app's Documents folder.
	NSString *path = [GXDocumentsDir() stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
	GXOpenURL([@"shareddocuments://" stringByAppendingString:path]);
}

- (void)onTelegram { GXOpenURL(kTelegramURL); }
- (void)onSite     { GXOpenURL(kSiteURL); }

- (void)presentSheet:(UIAlertController *)sheet fromView:(UIView *)v
{
	sheet.popoverPresentationController.sourceView = v ?: self.view;
	sheet.popoverPresentationController.sourceRect = v ? v.bounds : CGRectMake(self.view.bounds.size.width / 2, self.view.bounds.size.height / 2, 1, 1);
	[self presentViewController:sheet animated:YES completion:nil];
}

- (void)toast:(NSString *)title message:(NSString *)msg
{
	UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
	[a addAction:[UIAlertAction actionWithTitle:GXL(@"ok") style:UIAlertActionStyleCancel handler:nil]];
	[self presentViewController:a animated:YES completion:nil];
}

- (void)selectLanguage:(NSString *)token
{
	if (token.length == 0) {
		[NSUserDefaults.standardUserDefaults removeObjectForKey:kPrefGameLang];
	} else {
		[NSUserDefaults.standardUserDefaults setObject:token forKey:kPrefGameLang];
	}
	[self buildUI];   // the launcher follows the game language
}

- (void)onChangeLanguage
{
	NSArray *installed = GXInstalledLanguages();
	UIAlertController *s = [UIAlertController alertControllerWithTitle:GXL(@"lang_title") message:nil
	                                                    preferredStyle:UIAlertControllerStyleActionSheet];
	[s addAction:[UIAlertAction actionWithTitle:GXL(@"default_lang") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
		[self selectLanguage:nil];
	}]];
	for (NSString *t in installed) {
		if ([t isEqualToString:@"english"]) continue;
		[s addAction:[UIAlertAction actionWithTitle:GXLanguageDisplayName(t) style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
			[self selectLanguage:t];
		}]];
	}
	[s addAction:[UIAlertAction actionWithTitle:GXL(@"cancel") style:UIAlertActionStyleCancel handler:nil]];
	[self presentSheet:s fromView:_langStatus];
}

// --- GeneralsOnline ----------------------------------------------------------------------------
// Flow of the reference client and the Android launcher: GET LoginCode, open the website with
// that code (the website handles sign-in AND account creation), poll CheckLogin once a second.
- (void)onSignIn
{
	_signInButton.enabled = NO;
	[self setOnlineMessage:GXL(@"contacting")];
	NSURLRequest *req = [NSURLRequest requestWithURL:[NSURL URLWithString:[kAPIBase stringByAppendingString:@"LoginCode"]]
	                                     cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:10];
	[[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
		id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
		NSString *code = GXJBool(json, @"success") ? GXJStr(json, @"login_code") : nil;
		dispatch_async(dispatch_get_main_queue(), ^{
			if (code.length == 0) {
				[self setOnlineMessage:[NSString stringWithFormat:@"%@%@", GXL(@"no_code"),
				                        err ? [@"\n" stringByAppendingString:err.localizedDescription] : @""]];
				return;
			}
			self->_loginCode = code;
			self->_pollAttempt = 0;
			[self->_pollTimer invalidate];
			self->_pollTimer = [NSTimer scheduledTimerWithTimeInterval:kPollInterval target:self
			                                                  selector:@selector(pollOnce) userInfo:nil repeats:NO];
			[self setOnlineMessage:GXL(@"finish_browser")];
			GXOpenURL([NSString stringWithFormat:kLoginURLFmt, code]);
		});
	}] resume];
}

- (void)pollOnce
{
	NSMutableDictionary *body = GXIdentityBody();
	body[@"code"] = _loginCode ?: @"";
	body[@"client_id"] = kClientId;
	GXPostJSON(@"CheckLogin", body, nil, ^(NSInteger status, NSDictionary *json, NSString *error) {
		if (self->_pollTimer == nil) return;  // cancelled (Play / sign-out)
		if (json == nil) {
			[self stopPolling:[NSString stringWithFormat:@"%@\n%@", GXL(@"net_error"), error ?: @""]];
			return;
		}
		if (status == 423) {
			NSString *reason = GXJStr(json, @"ban_reason");
			[self stopPolling:[NSString stringWithFormat:@"%@%@", GXL(@"banned"),
			                   reason.length ? [@"\n" stringByAppendingString:reason] : @""]];
			return;
		}
		if (GXJInt(json, @"result", -1) == 1) {
			GXWriteMarker(json);
			[self stopPolling:nil];
			NSString *name = GXJStr(json, @"display_name");
			[self toast:GXL(@"welcome_title") message:[NSString stringWithFormat:GXL(@"welcome"), name.length ? name : @"Commander"]];
			return;
		}
		if (++self->_pollAttempt >= kPollMaxAttempts) {
			[self stopPolling:GXL(@"timeout")];
			return;
		}
		self->_pollTimer = [NSTimer scheduledTimerWithTimeInterval:kPollInterval target:self
		                                                  selector:@selector(pollOnce) userInfo:nil repeats:NO];
	});
}

- (void)stopPolling:(NSString *)message
{
	[_pollTimer invalidate];
	_pollTimer = nil;
	_loginCode = nil;
	[self setOnlineMessage:message];
}

- (void)onSignOut
{
	[_pollTimer invalidate];
	_pollTimer = nil;
	[[NSFileManager defaultManager] removeItemAtPath:GXMarkerPath() error:nil];
	[self setOnlineMessage:nil];
}

// Session tokens expire after a few hours; trade the cached refresh token for a fresh session
// before the engine reads the marker (GeneralsOnlineSession.refreshSessionAsync on Android).
- (void)refreshSessionSilently
{
	NSString *refresh = GXReadMarker()[@"refresh_token"];
	if (refresh.length == 0) return;
	GXPostJSON(@"LoginWithToken", GXIdentityBody(), refresh, ^(NSInteger status, NSDictionary *json, NSString *error) {
		if (json != nil && GXJInt(json, @"result", -1) == 1) {
			GXWriteMarker(json);
			[self refreshOnlineStatus];
		}
	});
}
@end

// ---------------------------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------------------------
void GX_RunIOSLauncher(void)
{
	@autoreleasepool {
		fprintf(stderr, "INFO: iOS launcher: showing (game data %s)\n",
		        GXBundleHasGameData() ? "built in" : GXHasGameData() ? "in Documents" : "MISSING");
		fflush(stderr);
		GXLauncherViewController *vc = [GXLauncherViewController new];
		UIWindowScene *scene = nil;
		for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
			if ([s isKindOfClass:UIWindowScene.class]) { scene = (UIWindowScene *)s; break; }
		}
		UIWindow *window = scene ? [[UIWindow alloc] initWithWindowScene:scene]
		                         : [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
		window.rootViewController = vc;
		window.windowLevel = UIWindowLevelNormal + 1;
		[window makeKeyAndVisible];

		// SDL_main runs on the main thread inside the app's run loop (SDL's own message boxes
		// pump it the same way), so UIKit stays fully interactive while we wait here.
		while (!vc.finished) {
			@autoreleasepool {
				[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
				                         beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
			}
		}
		[vc dismissViewControllerAnimated:NO completion:nil];
		window.hidden = YES;
		window.rootViewController = nil;
		const char *lang = getenv("GENERALSX_TEXT_LANGUAGE");
		const char *pack = getenv("GENERALSX_TEXT_FILE");
		fprintf(stderr, "INFO: iOS launcher: closed, starting engine (text language %s%s%s)\n",
		        lang ? lang : "?", pack ? ", pack " : "", pack ? pack : "");
		fflush(stderr);
	}
}

// GeneralsX @feature iOS port 08/12/2026 (Ahmed Hasanen) Live log to a PC on the same Wi-Fi: reads
// the log file from its start and sends every byte written to it to GX_LOG_STREAM over TCP, so a
// freeze can be read on the PC while it happens. Reading the file (rather than hooking stderr)
// also carries the crash handler's and the watchdog's lines, which write the fd directly.
static bool GXLogStreamSendAll(int sock, const char *buf, size_t len)
{
	while (len > 0) {
		ssize_t n = send(sock, buf, len, 0);
		if (n <= 0) return false;
		buf += n;
		len -= (size_t)n;
	}
	return true;
}

static int GXLogStreamConnect(const std::string &host, const std::string &port)
{
	struct addrinfo hints = {};
	hints.ai_family = AF_UNSPEC;
	hints.ai_socktype = SOCK_STREAM;
	struct addrinfo *res = nullptr;
	if (getaddrinfo(host.c_str(), port.c_str(), &hints, &res) != 0 || res == nullptr) return -1;
	int sock = -1;
	for (struct addrinfo *ai = res; ai != nullptr; ai = ai->ai_next) {
		sock = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
		if (sock < 0) continue;
		int one = 1;
		setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
		setsockopt(sock, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
		if (connect(sock, ai->ai_addr, ai->ai_addrlen) == 0) break;
		close(sock);
		sock = -1;
	}
	freeaddrinfo(res);
	return sock;
}

void GX_StartIOSLogStream(const char *logPath)
{
	const char *target = getenv("GX_LOG_STREAM");
	if (target == nullptr || target[0] == '\0' || logPath == nullptr) return;
	std::string spec(target);
	std::string host = spec;
	std::string port = "7878";
	size_t colon = spec.rfind(':');
	if (colon != std::string::npos && spec.find(':') == colon) {  // one colon: host:port (not IPv6)
		host = spec.substr(0, colon);
		port = spec.substr(colon + 1);
	}
	std::string path(logPath);
	std::thread([host, port, path]() {
		pthread_setname_np("gx-logstream");
		int fd = -1;
		while (fd < 0) {
			fd = open(path.c_str(), O_RDONLY);
			if (fd < 0) std::this_thread::sleep_for(std::chrono::milliseconds(500));
		}
		char buf[16384];
		for (;;) {
			int sock = GXLogStreamConnect(host, port);
			if (sock < 0) {
				std::this_thread::sleep_for(std::chrono::seconds(2));
				continue;
			}
			// Every (re)connection starts from the top, so the PC always holds the whole log.
			lseek(fd, 0, SEEK_SET);
			char hello[256];
			snprintf(hello, sizeof(hello), "===== GeneralsZH iOS live log (%s) =====\n", path.c_str());
			bool ok = GXLogStreamSendAll(sock, hello, strlen(hello));
			while (ok) {
				ssize_t n = read(fd, buf, sizeof(buf));
				if (n > 0) {
					ok = GXLogStreamSendAll(sock, buf, (size_t)n);
				} else {
					std::this_thread::sleep_for(std::chrono::milliseconds(200));
				}
			}
			close(sock);
			std::this_thread::sleep_for(std::chrono::seconds(1));
		}
	}).detach();
}
