ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:17.0
THEOS_PACKAGE_SCHEME ?= rootless

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = KeyboardShell17
KeyboardShell17_FILES = Tweak.m KeyboardViews.m Keyplane.m KeyplaneImages.m KeyPreview.m Dock.m CandidateBar.m Snapshots.m RimEffects.m GaussianBackground.m
KeyboardShell17_CFLAGS = -fobjc-arc -fvisibility=hidden -Wall -Wextra -Wno-deprecated-declarations
KeyboardShell17_FRAMEWORKS = UIKit QuartzCore CoreGraphics

include $(THEOS_MAKE_PATH)/tweak.mk
