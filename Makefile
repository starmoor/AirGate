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

airgated_FILES = src/daemon/main.m src/daemon/AGRpcServer.m src/daemon/AGRpcHandlers+System.m src/daemon/AGRpcHandlers+Network.m src/daemon/AGRpcHandlers+Services.m src/daemon/AGNetworkMonitor.m src/daemon/AGNetTools.m src/daemon/AGNetConfigManager.m src/daemon/AGRouteArpManager.m src/daemon/AGDhcpConfigManager.m src/daemon/AGTelemetry.m src/daemon/AGPfEngine.m src/daemon/AGPfStateInspector.m src/daemon/AGCapture.m src/daemon/AGHotspotController.m src/daemon/AGFailoverWatcher.m src/daemon/AGDnsSnooper.m src/daemon/AGTlsSnooper.m src/daemon/AGMdnsReflector.m src/daemon/AGBonjourBrowser.m src/daemon/AGLocalDnsServer.m src/daemon/AGIpv6Gateway.m src/daemon/AGLanScanner.m src/daemon/AGUpnpIgdServer.m src/daemon/AGUpnpXml.m src/daemon/AGWifiKeepAlive.m src/daemon/AGPowerGuard.m src/daemon/AGGatewayTuning.m src/daemon/AGBridgeManager.m src/daemon/AGWiFiRadio.m src/daemon/AGCellularRadio.m src/daemon/AGEgressInspector.m src/daemon/AGDiagnostics.m src/daemon/AGNatPmpServer.m src/daemon/AGUsbWanWatcher.m src/daemon/AGTopologyBuilder.m src/shared/AGConfig.m src/shared/AGIPv4Classifier.m src/shared/AGLog.m
airgated_CFLAGS = $(COMMON_CFLAGS)
airgated_LDFLAGS = $(COMMON_LDFLAGS) -lresolv
airgated_CODESIGN_FLAGS = -Sentitlements.plist
airgated_INSTALL_PATH = /usr/libexec

airgatectl_FILES = src/cli/main.m src/cli/AGCliCommands.m src/cli/AGCliFormatters.m src/shared/AGRpcClient.m
airgatectl_CFLAGS = $(COMMON_CFLAGS)
airgatectl_LDFLAGS = $(COMMON_LDFLAGS)
airgatectl_CODESIGN_FLAGS = -Sentitlements.plist
airgatectl_INSTALL_PATH = /usr/bin

BUNDLE_NAME = AirGatePrefs
AirGatePrefs_FILES = src/prefs/AGPrefsController.m src/shared/AGRpcClient.m
AirGatePrefs_CFLAGS = $(COMMON_CFLAGS)
AirGatePrefs_LDFLAGS = $(COMMON_LDFLAGS)
AirGatePrefs_INSTALL_PATH = /Library/PreferenceBundles
AirGatePrefs_PRIVATE_FRAMEWORKS = Preferences
AirGatePrefs_RESOURCE_DIRS = src/prefs/Resources

APPLICATION_NAME = AirGate
AirGate_FILES = src/app/main.m src/app/AGAppTheme.m src/app/AGVisualWidgets.m src/app/AGAppDataStore.m src/app/AGFlowPipelineView.m src/app/AGTopologyCanvasView.m src/app/AGGatewayViewController.m src/app/AGTopologyModalController.m src/app/AGUplinkPickerController.m src/app/AGNetworkViewController.m src/app/AGInterfaceDetailController.m src/app/AGInspectViewController.m src/app/AGToolsViewController.m src/app/AGHotspotSettingsController.m src/app/AGServicesController.m src/app/AGAuxControllers.m src/app/AGAdapterHelper.m src/shared/AGIPv4Classifier.m src/shared/AGRpcClient.m
AirGate_CFLAGS = $(COMMON_CFLAGS)
AirGate_LDFLAGS = $(COMMON_LDFLAGS)
AirGate_FRAMEWORKS = UIKit Foundation QuartzCore
AirGate_CODESIGN_FLAGS = -Sentitlements.plist
AirGate_RESOURCE_DIRS = src/app/Resources

include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/tool.mk
include $(THEOS_MAKE_PATH)/bundle.mk
include $(THEOS_MAKE_PATH)/application.mk

before-package::
	chmod 755 "$(THEOS_STAGING_DIR)/DEBIAN/postinst" "$(THEOS_STAGING_DIR)/DEBIAN/prerm" "$(THEOS_STAGING_DIR)/DEBIAN/postrm" 2>/dev/null || true
	chmod 644 "$(THEOS_STAGING_DIR)/Library/LaunchDaemons/com.starmoor.airgated.plist" "$(THEOS_STAGING_DIR)/var/jb/Library/LaunchDaemons/com.starmoor.airgated.plist" 2>/dev/null || true
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
	find "$(THEOS_STAGING_DIR)" -type f \( -name "*.dylib" -o -name "AirGatePrefs" \) -exec ldid -S {} +
	ldid -Sentitlements.plist "$(THEOS_STAGING_DIR)/usr/libexec/airgated"
	ldid -Sentitlements.plist "$(THEOS_STAGING_DIR)/usr/bin/airgatectl"
	ldid -Sentitlements.plist "$(THEOS_STAGING_DIR)/Applications/AirGate.app/AirGate"
	sed -e 's/^Package: com\.starmoor\.airgate$$/Package: com.starmoor.airgate.roothide/' \
	    -e 's/^Name: AirGate$$/Name: AirGate (roothide)/' \
	    "$(THEOS_STAGING_DIR)/DEBIAN/control" > "$(THEOS_STAGING_DIR)/DEBIAN/control.tmp" \
	  && mv "$(THEOS_STAGING_DIR)/DEBIAN/control.tmp" "$(THEOS_STAGING_DIR)/DEBIAN/control"
else
	if [ -f "$(THEOS_STAGING_DIR)/var/jb/Library/LaunchDaemons/com.starmoor.airgated.plist" ]; then \
	  sed 's|/usr/libexec/airgated|/var/jb/usr/libexec/airgated|g' \
	      "$(THEOS_STAGING_DIR)/var/jb/Library/LaunchDaemons/com.starmoor.airgated.plist" > "$(THEOS_STAGING_DIR)/var/jb/Library/LaunchDaemons/com.starmoor.airgated.plist.tmp" \
	    && mv "$(THEOS_STAGING_DIR)/var/jb/Library/LaunchDaemons/com.starmoor.airgated.plist.tmp" "$(THEOS_STAGING_DIR)/var/jb/Library/LaunchDaemons/com.starmoor.airgated.plist"; \
	fi
endif
