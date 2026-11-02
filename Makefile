ARCHS = arm64 arm64e
TARGET = iphone:16.5:14.0

# One build number for the loader and every slice of the core: Theos runs a
# sub-make per instance and architecture, and they inherit the exported value.
ifeq ($(FG_CORE_BUILD),)
export FG_CORE_BUILD := $(shell date +%s)
endif
export FG_CORE_VERSION := $(shell cat VERSION)

include $(THEOS)/makefiles/common.mk

# fuckgram.dylib is the loader injected into the IPA; FuckgramCore.dylib holds
# every feature and can be replaced from the server (see Loader/Loader.c).
TWEAK_NAME = fuckgram
LIBRARY_NAME = FuckgramCore

fuckgram_FILES = Loader/Loader.c
fuckgram_CFLAGS = -DFG_BUNDLED_BUILD=$(FG_CORE_BUILD)

FuckgramCore_FILES = $(shell find Sources \( -name '*.swift' -o -name '*.m' -o -name '*.xm' \))
FuckgramCore_SWIFTFLAGS = -ISources/tgapiC/include
FuckgramCore_CFLAGS = -fobjc-arc -ISources/tgapiC/include -Wno-deprecated-declarations -Wno-unused-function \
	-DFG_CORE_BUILD=$(FG_CORE_BUILD) -DFG_CORE_VERSION=$(FG_CORE_VERSION)
FuckgramCore_FRAMEWORKS = CoreServices QuartzCore CoreLocation MapKit AVFoundation
# library.mk ignores _LOGOS_DEFAULT_GENERATOR; without this, logos emits
# MobileSubstrate hooks and links CydiaSubstrate, which a sideloaded IPA lacks.
FuckgramCore_LOGOSFLAGS = -c generator=internal
FuckgramCore_RESOURCE_FILES = Sources/tgapi/Resources
FuckgramCore_INSTALL_PATH = /Library/Fuckgram

# Copy TGExtra.bundle manually during the packaging step
after-stage::
	@echo ">>> Copying Choco.bundle into .deb package..."
	@mkdir -p $(THEOS_STAGING_DIR)/Library/Application\ Support/TGExtra
	@cp -a TGExtra.bundle $(THEOS_STAGING_DIR)/Library/Application\ Support/TGExtra

include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/library.mk

# Build and hand the core to the server on this machine.
publish: all
	python3 Server/fuckgram_server.py publish $(THEOS_OBJ_DIR)/FuckgramCore.dylib --notes "$(NOTES)"
