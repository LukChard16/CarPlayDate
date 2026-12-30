#import "CarPlayDateRootListController.h"
#import <UIKit/UIKit.h>
#import <spawn.h>
#include <sys/wait.h>

// jbroot() is exported by libroothide.dylib, which roothide injects into
// processes. Weak import + NULL check: if the symbol is unavailable, fall back
// to the original absolute path so the settings page can never crash on a
// missing symbol.
extern const char *jbroot(const char *path) __attribute__((weak));

@interface UIScreen (CarPlayDatePrivate)
- (BOOL)_isCarScreen;
@end

// Original Airaw getCarPlay (0x518c): walk UIScreen.screens, any _isCarScreen
// means CarPlay is currently connected.
static BOOL CPCarPlayConnected(void) {
    for (UIScreen *screen in [UIScreen screens]) {
        if ([screen respondsToSelector:@selector(_isCarScreen)] &&
            [screen _isCarScreen]) {
            return YES;
        }
    }
    return NO;
}

// Original Airaw KillCarPlay_Status (0x5280): posix_spawn /usr/bin/killall -9
// on the five CarPlay processes + waitpid. Only difference: roothide path is
// resolved through jbroot() when available.
static void CPRestartCarPlay(void) {
    if (CPCarPlayConnected()) return;  // FUN_00008f64: connected -> no-op

    const char *killallPath = "/usr/bin/killall";
    if (jbroot) {
        const char *resolved = jbroot("/usr/bin/killall");
        if (resolved) killallPath = resolved;
    }

    char *argv[] = {
        "killall", "-9",
        "CarPlay", "CarWebView", "carkitd", "CarPlayWallpaper", "CarPlayTemplateUIHost",
        NULL
    };
    pid_t pid = -1;
    int ret = posix_spawn(&pid, killallPath, NULL, NULL, argv, NULL);
    if (ret == 0 && pid > 0) {
        int status = 0;
        waitpid(pid, &status, 0);
    }
}

@implementation CarPlayDateRootListController

- (NSArray *)specifiers {
	if (!_specifiers) {
		NSBundle *bundle = [NSBundle bundleForClass:[self class]];
		_specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self bundle:bundle];
	}
	return _specifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // No confirmation alert per request: tapping restarts CarPlay immediately.
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"重启 CarPlay"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(cpd_restartCarPlay)];
}

- (void)cpd_restartCarPlay {
    CPRestartCarPlay();
}

@end
