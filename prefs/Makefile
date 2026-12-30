TARGET := iphone:clang:16.5:15.0
THEOS_PACKAGE_SCHEME := roothide
ARCHS = arm64 arm64e
FINALPACKAGE = 1

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = CarPlayDate
CarPlayDate_FILES = CarPlayDateRootListController.m CarPlayDateNativeListController.m CPClockCell.m CPStepperCell.m
CarPlayDate_INSTALL_PATH = /Library/PreferenceBundles
CarPlayDate_FRAMEWORKS = UIKit
CarPlayDate_PRIVATE_FRAMEWORKS = Preferences
# jbroot() is weak-imported in the root controller; resolve at runtime from
# libroothide.dylib so a symbol miss degrades to the original absolute path
# instead of crashing the settings page.
CarPlayDate_LDFLAGS = -Wl,-undefined,dynamic_lookup
CarPlayDate_CFLAGS = -fobjc-arc -Wno-deprecated-declarations

include $(THEOS_MAKE_PATH)/bundle.mk
