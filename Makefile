ARCHS = arm64 arm64e
TARGET = iphone:16.5:14.0

# One build number for every slice: Theos runs a sub-make per architecture,
# and they inherit the exported value.
ifeq ($(FG_CORE_BUILD),)
export FG_CORE_BUILD := $(shell date +%s)
endif
export FG_CORE_VERSION := $(shell cat VERSION)

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = fuckgram

$(TWEAK_NAME)_FILES = $(shell find Sources \( -name '*.swift' -o -name '*.m' -o -name '*.xm' -o -name '*.c' \))
$(TWEAK_NAME)_SWIFTFLAGS = -ISources/tgapiC/include
$(TWEAK_NAME)_CFLAGS = -fobjc-arc -ISources/tgapiC/include -Wno-deprecated-declarations -Wno-unused-function \
	-DFG_CORE_BUILD=$(FG_CORE_BUILD) -DFG_CORE_VERSION=$(FG_CORE_VERSION)
# A downloaded build is dlopened next to the injected one (Core/FGCoreGate.c);
# distinct install names keep dyld from treating them as the same image.
$(TWEAK_NAME)_LDFLAGS = -Wl,-install_name,@rpath/fuckgram-$(FG_CORE_BUILD).dylib
$(TWEAK_NAME)_FRAMEWORKS = CoreServices QuartzCore CoreLocation MapKit AVFoundation
$(TWEAK_NAME)_LOGOS_DEFAULT_GENERATOR = internal
$(TWEAK_NAME)_RESOURCE_FILES = Sources/tgapi/Resources

# Copy TGExtra.bundle manually during the packaging step
after-stage::
	@echo ">>> Copying Choco.bundle into .deb package..."
	@mkdir -p $(THEOS_STAGING_DIR)/Library/Application\ Support/TGExtra
	@cp -a TGExtra.bundle $(THEOS_STAGING_DIR)/Library/Application\ Support/TGExtra

include $(THEOS_MAKE_PATH)/tweak.mk

# Build and hand the result to the update server on this machine.
publish: all
	python3 Server/fuckgram_server.py publish $(THEOS_OBJ_DIR)/fuckgram.dylib --notes "$(NOTES)"
