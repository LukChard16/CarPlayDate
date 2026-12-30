TARGET := iphone:clang:16.5:15.0
THEOS_PACKAGE_SCHEME := roothide
ARCHS = arm64 arm64e
DEBUG = 0
FINALPACKAGE = 1

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = CarPlayDate
CarPlayDate_FILES = Tweak.xm
CarPlayDate_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter
# -lsubstrate: bind MSHook* to theos roothide stub, overriding Logos's
#   autolink of the bare-absolute CydiaSubstrate.tbd (AirawDate issue).
# dynamic_lookup: jbroot() resolves at runtime from libroothide.dylib.
CarPlayDate_LDFLAGS = -Wl,-undefined,dynamic_lookup \
	-lsubstrate

include $(THEOS_MAKE_PATH)/tweak.mk

after-stage::
	$(ECHO_NOTHING)cp -f layout/DEBIAN/control $(THEOS_STAGING_DIR)/DEBIAN/control 2>/dev/null || true$(ECHO_END)
