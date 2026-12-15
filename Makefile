# Shotter: build, install and run.
#
#   make install   build, sign, copy to /Applications, and launch
#   make run       build and launch from ./build (no install)
#   make test      unit tests
#   make uninstall remove /Applications/Shotter.app
#
# Signing identity: SHOTTER_SIGN_IDENTITY="Apple Development: Name (TEAMID)" make install

APP_NAME   := Shotter
BUILD_APP  := build/$(APP_NAME).app
INSTALL_DIR ?= /Applications
INSTALLED  := $(INSTALL_DIR)/$(APP_NAME).app

.PHONY: all build app install run test clean uninstall quit

all: app

build:
	swift build -c release --product $(APP_NAME)

app:
	scripts/build-app.sh

quit:
	@osascript -e 'tell application id "dev.shotter.Shotter" to quit' >/dev/null 2>&1 || true
	@sleep 0.5

install: app quit
	@echo "==> Installing to $(INSTALLED)"
	rm -rf "$(INSTALLED)"
	ditto "$(BUILD_APP)" "$(INSTALLED)"
	open "$(INSTALLED)"
	@echo "==> Shotter is running in your menu bar."

run: app quit
	open "$(BUILD_APP)"

test:
	swift test

clean:
	rm -rf .build build

uninstall: quit
	rm -rf "$(INSTALLED)"
