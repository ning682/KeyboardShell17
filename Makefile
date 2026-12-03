ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:17.0
THEOS_PACKAGE_SCHEME ?= rootless

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = KeyboardShell17
# Legacy files are retained for reference, but are deliberately not linked.
KeyboardShell17_FILES = GlassKeyboard.m
KeyboardShell17_CFLAGS = -fobjc-arc -fvisibility=hidden -Wall -Wextra -Wno-deprecated-declarations
KeyboardShell17_FRAMEWORKS = UIKit QuartzCore CoreGraphics

include $(THEOS_MAKE_PATH)/tweak.mk
