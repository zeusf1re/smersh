SHELL := /bin/bash
ROOT  := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
APP   := $(ROOT)/dist/Smersh.app
MODEL := $(ROOT)/vendor/models/ggml-large-v3-turbo-q5_0.bin
PLIST := $(HOME)/Library/LaunchAgents/com.smersh.app.plist

.PHONY: all app vendor model icon release dmg run install uninstall launchagent clean check ios-project ios-test ios-build

all: app

vendor:
	@$(ROOT)/scripts/fetch-vendor.sh

model: vendor
	@$(ROOT)/scripts/model.sh

icon:
	@$(ROOT)/scripts/make-icon.sh

release: app
	@$(ROOT)/scripts/package-release.sh
	@$(ROOT)/scripts/package-dmg.sh

dmg: app
	@$(ROOT)/scripts/package-dmg.sh

app: vendor model
	@$(ROOT)/scripts/build-app.sh

run: app
	@open "$(APP)"

install: app
	@$(ROOT)/scripts/install.sh

uninstall:
	@$(ROOT)/scripts/uninstall.sh

launchagent: app
	@$(ROOT)/scripts/install-launchagent.sh "$${SMERSH_INSTALL_DIR:-/Applications}/Smersh.app"

clean:
	rm -rf "$(ROOT)/build" "$(ROOT)/dist"

check: app
	@$(ROOT)/scripts/check.sh

XCODE_DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
IOS_DESTINATION ?= platform=iOS Simulator,name=iPhone 18 Pro,OS=27.3
IOS_PROJECT := $(ROOT)/ios/Smersh.xcodeproj

ios-project:
	cd "$(ROOT)/ios" && xcodegen generate

ios-build: ios-project
	DEVELOPER_DIR="$(XCODE_DEVELOPER_DIR)" xcodebuild \
		-project "$(IOS_PROJECT)" -scheme Smersh \
		-destination "$(IOS_DESTINATION)" \
		-derivedDataPath "$(ROOT)/build/ios" build

ios-test: ios-project
	DEVELOPER_DIR="$(XCODE_DEVELOPER_DIR)" xcodebuild test \
		-project "$(IOS_PROJECT)" -scheme Smersh \
		-destination "$(IOS_DESTINATION)" \
		-derivedDataPath "$(ROOT)/build/ios"
