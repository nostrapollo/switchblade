// Single-process grant, tap failure and revocation test. Real run loop, Mach
// ports, snippet matcher and candidate queue. No system taps, posts or UI.
#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>
#include <assert.h>
#include "switchblade_internal.h"

static bool trusted, posting, enabled, refuse, headless;
static unsigned installs, expansions;
static CGEventTapCallBack callback;

static void receive(CFMachPortRef port, void *msg, CFIndex len, void *info) {
    (void)port; (void)msg; (void)len; (void)info;
}

static CFMachPortRef test_tap(CGEventMask mask, CGEventTapCallBack cb) {
    assert(mask & CGEventMaskBit(kCGEventKeyDown));
    installs++;
    callback = cb;
    if (refuse) return NULL;
    return CFMachPortCreate(NULL, receive, NULL, NULL);
}

// Keep the foreground target deterministic without reading the real front app.
@interface TestTarget : NSObject
@end
@implementation TestTarget
+ (TestTarget *)currentApplication { return nil; }
+ (TestTarget *)sharedWorkspace { static TestTarget *ws; if (!ws) ws = [TestTarget new]; return ws; }
- (NSNotificationCenter *)notificationCenter { return NSNotificationCenter.defaultCenter; }
- (TestTarget *)frontmostApplication { return self; }
- (pid_t)processIdentifier { return 12345; }
- (NSString *)bundleIdentifier { return @"test.editor"; }
- (BOOL)terminated { return NO; }
- (BOOL)active { return NO; }
@end

#define AXIsProcessTrusted() trusted
#define CGPreflightPostEventAccess() (assert(trusted), posting)
#include "switchblade_mac_util.h"
#define IsSecureEventInputEnabled() false
#define CGEventTapCreate(loc, place, opts, mask, cb, ctx) test_tap(mask, cb)
#define CGEventTapIsEnabled(tap) enabled
#define CGEventTapEnable(tap, on) (enabled = (on))
#define NSWorkspace TestTarget
#define NSRunningApplication TestTarget
#include "snippets_mac.m"

uint64_t switchblade_desktop_live_host(uint64_t host) { return headless ? 0 : host; }
bool switchblade_desktop_is_headless(void) { return headless; }
bool ax_is_password_manager_bundle(NSString *bid) { (void)bid; return false; }
void switchblade_desktop_notify_host(uint64_t host, int32_t event) { assert(host == 1 && !event); }
void switchblade_desktop_expand_snippet_for_pid(pid_t pid, NSUInteger count, NSString *text, uint64_t back) {
    assert(pid == 12345 && count == 2 && [text isEqualToString:@"hello"] && back == 0);
    expansions++;
}

static bool sync_rules(void) {
    const char *rules = ";t\thello\n";
    return switchblade_mac_snippets_sync(1, (const uint8_t *)rules, strlen(rules)) != 0;
}

static void match_keyword(void) {
    CGEventRef key = CGEventCreateKeyboardEvent(NULL, 0, true);
    assert(key && enabled);
    CGEventSetFlags(key, 0);
    CGEventKeyboardSetUnicodeString(key, 2, (const UniChar[]){';', 't'});
    callback((CGEventTapProxy)g_snip_tap, kCGEventKeyDown, key, NULL);
    CFRelease(key);
    NSDate *timeout = [NSDate dateWithTimeIntervalSinceNow:1];
    while (!switchblade_mac_snippets_pending(1) && timeout.timeIntervalSinceNow > 0)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
    uint8_t bytes[32];
    assert(switchblade_mac_snippets_take(1, bytes, sizeof(bytes)) == 7);
    assert(!memcmp(bytes, "2\nhello", 7));
}

int main(void) {
    @autoreleasepool {
        assert(!g2_can_post_events() && !sync_rules());
        trusted = true;
        assert(!g2_can_post_events() && !sync_rules() && !installs);
        posting = true;
        assert(g2_can_post_events());
        refuse = true;
        assert(!sync_rules() && installs == 1);
        refuse = false;
        assert(sync_rules() && sync_rules() && installs == 2);
        match_keyword();
        assert(switchblade_mac_snippets_apply(1, (const uint8_t *)"hello", 5, 0) && expansions == 1);
        enabled = false;
        switchblade_snippets_on_panel_visible(true);
        assert(snip_tap_ready() && installs == 3);
        switchblade_snippets_on_panel_visible(false);
        CFMachPortInvalidate(g_snip_tap);
        assert(sync_rules() && installs == 4);
        match_keyword();
        trusted = false;
        assert(!sync_rules() && !g_snip_tap && !g_snip_rl_src);
        trusted = true;
        assert(sync_rules() && installs == 5);
        assert(!switchblade_mac_snippets_apply(1, (const uint8_t *)"hello", 5, 0));
        match_keyword();
        assert(switchblade_mac_snippets_apply(1, (const uint8_t *)"hello", 5, 0) && expansions == 2);
        assert(!switchblade_mac_snippets_sync(1, NULL, 0) && !g_snip_tap);
        headless = true;
        assert(!sync_rules() && installs == 5);
    }
    return 0;
}
