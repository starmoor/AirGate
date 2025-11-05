ARCHS = arm64 arm64e
TARGET = iphone:clang:16.5:15.0

ifeq ($(origin THEOS_PACKAGE_SCHEME),undefined)
ifneq ($(wildcard $(THEOS)/mod/roothide),)
THEOS_PACKAGE_SCHEME = roothide
else
THEOS_PACKAGE_SCHEME = rootless
endif
endif

ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
COMMON_CFLAGS = -fobjc-arc -Os -Isrc/shared -Isrc/daemon -DTHEOS_PACKAGE_SCHEME_ROOTHIDE=1
COMMON_LDFLAGS = -lroothide
else
COMMON_CFLAGS = -fobjc-arc -Os -Isrc/shared -Isrc/daemon -DTHEOS_PACKAGE_SCHEME_ROOTLESS=1
COMMON_LDFLAGS =
endif

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = AirGateWiFi AirGateMIS

AirGateWiFi_FILES = src/hooks/wifi/WiFiHook.x src/shared/AGConfig.m src/shared/AGLog.m
AirGateWiFi_CFLAGS = $(COMMON_CFLAGS)
AirGateWiFi_LDFLAGS = $(COMMON_LDFLAGS)

AirGateMIS_FILES = src/hooks/mis/MISHook.x src/shared/AGConfig.m src/shared/AGLog.m
AirGateMIS_CFLAGS = $(COMMON_CFLAGS)
AirGateMIS_LDFLAGS = $(COMMON_LDFLAGS)

TOOL_NAME = airgated airgatectl

airgated_FILES = src/daemon/main.m src/daemon/AGRpcServer.m src/daemon/AGNetworkMonitor.m src/shared/AGConfig.m src/shared/AGLog.m
airgated_CFLAGS = $(COMMON_CFLAGS)
airgated_LDFLAGS = $(COMMON_LDFLAGS)
airgated_CODESIGN_FLAGS = -Sentitlements.plist
airgated_INSTALL_PATH = /usr/libexec

airgatectl_FILES = src/cli/main.m
airgatectl_CFLAGS = $(COMMON_CFLAGS)
airgatectl_LDFLAGS = $(COMMON_LDFLAGS)
airgatectl_CODESIGN_FLAGS = -Sentitlements.plist
airgatectl_INSTALL_PATH = /usr/bin

include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/tool.mk

before-package::
	chmod 755 "$(THEOS_STAGING_DIR)/DEBIAN/postinst" "$(THEOS_STAGING_DIR)/DEBIAN/prerm" 2>/dev/null || true
	chmod 644 "$(THEOS_STAGING_DIR)/Library/LaunchDaemons/com.starmoor.airgated.plist" 2>/dev/null || true
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
	find "$(THEOS_STAGING_DIR)" -type f -name "*.dylib" -exec ldid -S {} +
	ldid -Sentitlements.plist "$(THEOS_STAGING_DIR)/usr/libexec/airgated"
	ldid -Sentitlements.plist "$(THEOS_STAGING_DIR)/usr/bin/airgatectl"
	sed -e 's/^Package: com\.starmoor\.airgate$$/Package: com.starmoor.airgate.roothide/' \
	    -e 's/^Name: AirGate$$/Name: AirGate (roothide)/' \
	    "$(THEOS_STAGING_DIR)/DEBIAN/control" > "$(THEOS_STAGING_DIR)/DEBIAN/control.tmp" \
	  && mv "$(THEOS_STAGING_DIR)/DEBIAN/control.tmp" "$(THEOS_STAGING_DIR)/DEBIAN/control"
endif
