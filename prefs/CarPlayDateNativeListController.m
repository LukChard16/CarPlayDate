#import "CarPlayDateNativeListController.h"

@implementation CarPlayDateNativeListController

- (NSArray *)specifiers {
	if (!_specifiers) {
		NSBundle *bundle = [NSBundle bundleForClass:[self class]];
		_specifiers = [self loadSpecifiersFromPlistName:@"Native" target:self bundle:bundle];
	}
	return _specifiers;
}

@end
