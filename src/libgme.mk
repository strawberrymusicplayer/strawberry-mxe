# This file is part of MXE. See LICENSE.md for licensing information.

PKG             := libgme
$(PKG)_WEBSITE  := https://github.com/libgme/game-music-emu
$(PKG)_DESCR    := Collection of video game music file emulators
$(PKG)_IGNORE   :=
$(PKG)_VERSION  := 0.6.6
$(PKG)_CHECKSUM := 26cc300d0259b694fa228502a51e5cda9c9897d6a82389fb93ce7a261511708d
$(PKG)_GH_CONF  := libgme/game-music-emu/releases/latest
$(PKG)_FILE     := game-music-emu-$($(PKG)_VERSION)-src.tar.gz
$(PKG)_SUBDIR   := game-music-emu-$($(PKG)_VERSION)
$(PKG)_URL      := https://github.com/libgme/game-music-emu/releases/download/$($(PKG)_VERSION)/$($(PKG)_FILE)
$(PKG)_DEPS     := cc

define $(PKG)_BUILD
    '$(TARGET)-cmake' -S '$(SOURCE_DIR)' -B '$(BUILD_DIR)' \
        -DCMAKE_BUILD_TYPE='$(MXE_BUILD_TYPE)' \
        -DBUILD_SHARED_LIBS=$(CMAKE_SHARED_BOOL) \
        -DBUILD_STATIC_LIBS=$(CMAKE_STATIC_BOOL) \
        -DENABLE_UBSAN=OFF '$(SOURCE_DIR)' \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5
    $(MAKE) -C '$(BUILD_DIR)' -j '$(JOBS)'
    $(MAKE) -C '$(BUILD_DIR)' -j 1 install
endef
