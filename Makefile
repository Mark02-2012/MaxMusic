ifeq ($(ROOTLESS),1)
THEOS_PACKAGE_SCHEME = rootless
else ifeq ($(ROOTHIDE),1)
THEOS_PACKAGE_SCHEME = roothide
endif

ARCHS = arm64
INSTALL_TARGET_PROCESSES = YouTubeMusic
TARGET = iphone:clang:16.5:13.0
PACKAGE_VERSION = 1.5

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = MaxMusic
$(TWEAK_NAME)_FILES = $(filter-out Source/Sideloading.x, $(wildcard Source/*.x))
$(TWEAK_NAME)_FILES += $(shell find Source -name '*.m')
# .xm files (NavBar.xm, VolumeBar/VolumeBar.xm), as in the original YTMusicUltimate Makefile
$(TWEAK_NAME)_FILES += $(shell find Source -name '*.xm')
# Integrated tweaks (VolumeBoostYT, YouMusicPiP, Return YouTube Music Dislike): all of their sources
# live in Source/Integrated and are built into the one MaxMusic dylib.
$(TWEAK_NAME)_FILES += $(shell find Source/Integrated -name '*.x')
ADDITIONAL_CFLAGS = -Wno-error -Wno-incomplete-umbrella -Wno-module-import-in-implementation -w
$(TWEAK_NAME)_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-incomplete-umbrella -Wno-error -w -DTWEAK_VERSION=$(PACKAGE_VERSION)
$(TWEAK_NAME)_FRAMEWORKS = UIKit Foundation AVFoundation AVKit CoreMedia MediaToolbox QuartzCore AudioToolbox VideoToolbox MediaPlayer
$(TWEAK_NAME)_OBJ_FILES = $(shell find Source/Utils/lib -name '*.a')
$(TWEAK_NAME)_LIBRARIES = bz2 c++ iconv z
ifeq ($(SIDELOADING),1)
$(TWEAK_NAME)_FILES += Source/Sideloading.x
endif

include $(THEOS_MAKE_PATH)/tweak.mk
