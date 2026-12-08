VERSION ?= $(shell git describe --tags --match 'v*' --abbrev=0 2>/dev/null | sed 's/^v//' || true)
VERSION := $(or $(VERSION),0.1.0)
# "-" signs ad hoc. With a Developer ID: make dmg SIGN_ID="Developer ID Application: ..."
SIGN_ID ?= -
ARCHS ?= arm64 x86_64

CLT := /Library/Developer/CommandLineTools
ifeq ($(shell xcode-select -p),$(CLT))
# Without Xcode, the testing macros have to be pointed out.
TEST_FLAGS := -Xswiftc -plugin-path -Xswiftc $(CLT)/usr/lib/swift/host/plugins/testing
endif

APP := build/LiquidNFS.app
DMG := dist/LiquidNFS.dmg
IPA := dist/LiquidNFS.ipa

# SwiftPM labels the app with the oldest system it runs on instead of the SDK it was built with, and macOS decides
# how the app looks by that label.
stamp = vtool -set-build-version macos 26.0 $$(xcrun --sdk macosx --show-sdk-version) -replace -output $(1)/Contents/MacOS/LiquidNFS $(1)/Contents/MacOS/LiquidNFS 2>/dev/null

.DEFAULT_GOAL := help
.PHONY: help setup macos-app dmg ipa run demo install screenshots test test-nfs xcodeproj ios-sim clean

help: ## Show this list
	@grep -hE '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  \033[36mmake %-11s\033[0m %s\n", $$1, $$2}'

setup: ## Fetch libnfs
	@git submodule update --init

macos-app: setup ## Build the Mac app
	@rm -rf $(APP) && mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	@for arch in $(ARCHS); do \
		swift build -c release --product LiquidNFS --triple $$arch-apple-macosx26.0 --scratch-path .build/$$arch || exit 1; \
		cp "$$(swift build -c release --triple $$arch-apple-macosx26.0 --scratch-path .build/$$arch --show-bin-path)/LiquidNFS" build/LiquidNFS-$$arch || exit 1; \
	done
	@lipo -create $(ARCHS:%=build/LiquidNFS-%) -output $(APP)/Contents/MacOS/LiquidNFS && rm $(ARCHS:%=build/LiquidNFS-%)
	@$(call stamp,$(APP))
	@cp Support/macOS/Info.plist $(APP)/Contents/
	@cp -R Support/macOS/AppIcon.icns Support/*.lproj LICENSE $(APP)/Contents/Resources/
	@plutil -replace CFBundleShortVersionString -string $(VERSION) $(APP)/Contents/Info.plist
	@plutil -replace CFBundleVersion -string $(VERSION) $(APP)/Contents/Info.plist
	@codesign --force --options runtime --sign "$(SIGN_ID)" $(APP)
	@echo "→ $(APP)"

dmg: macos-app ## Build the Mac disk image
	@rm -rf build/dmg $(DMG) && mkdir -p build/dmg dist
	@cp -R $(APP) build/dmg/ && ln -s /Applications build/dmg/Applications
	@hdiutil create -quiet -volname LiquidNFS -srcfolder build/dmg -format ULMO $(DMG)
	@echo "→ $(DMG)"

run: macos-app ## Build and open the Mac app
	@# It stays in the menu bar, and "open" would just bring the old one forward.
	@pkill -x LiquidNFS && sleep 1 || true
	@open $(APP)

demo: macos-app ## Open the Mac app with made-up shares, no server needed
	@LIQUIDNFS_DEMO=1 $(APP)/Contents/MacOS/LiquidNFS

install: macos-app ## Copy the Mac app to /Applications
	@rm -rf /Applications/LiquidNFS.app && cp -R $(APP) /Applications/
	@echo "→ /Applications/LiquidNFS.app"

SHOT_FLAGS := -Xswiftc -DSCREENSHOTS --scratch-path .build/screenshots
# Through "open", so the window comes to the front and looks active. $(1) is the file, $(2) other variables.
shot = @open -W -n build/shot.app --env LIQUIDNFS_SHOT=$(CURDIR)/$(1) $(foreach v,$(2),--env $(v)) --stdout $(CURDIR)/build/shot.log --args -AppleLanguages '(en)' -AppleLocale en_US -ApplePersistenceIgnoreState YES
screenshots: setup ## Retake the Mac screenshots in docs/ (needs ImageMagick and webp)
	@swift build -c release --product LiquidNFS $(SHOT_FLAGS)
	@mkdir -p build/shot.app/Contents/MacOS docs/screenshots && cp Support/macOS/Info.plist build/shot.app/Contents/
	@cp "$$(swift build -c release $(SHOT_FLAGS) --show-bin-path)/LiquidNFS" build/shot.app/Contents/MacOS/
	@$(call stamp,build/shot.app)
	@codesign --force --sign - build/shot.app
	$(call shot,docs/screenshots/mac-dark.png,LIQUIDNFS_DEMO=1)
	$(call shot,docs/screenshots/mac-light.png,LIQUIDNFS_DEMO=Photos LIQUIDNFS_LIGHT=1)
	$(call shot,docs/screenshots/mac-music.png,LIQUIDNFS_DEMO=Music)
	$(call shot,docs/screenshots/mac-editor.png,LIQUIDNFS_DEMO=editor)
	@mkdir -p build/film && rm -f build/film/*.png
	$(call shot,build/film/%03d.png,LIQUIDNFS_DEMO=1)
	@img2webp -loop 0 -lossy -q 62 -m 6 -d 50 build/film/*.png -o docs/screenshots/liquid.webp >/dev/null
	@for f in docs/screenshots/*.png; do magick $$f -profile '/System/Library/ColorSync/Profiles/sRGB Profile.icc' -strip -resize '1800>' -define png:compression-level=9 $$f; done

test: setup ## Run the unit tests
	@swift test $(TEST_FLAGS)

test-nfs: setup ## Run the tests against a local NFS server (needs Go)
	@mkdir -p build/export && cd Tests/server && go build -o ../../build/testserver .
	@build/testserver 20491 $(CURDIR)/build/export & server=$$!; sleep 1; \
		NFS_TEST_PORT=20491 NFS_TEST_ROOT=$(CURDIR)/build/export swift test $(TEST_FLAGS); code=$$?; kill $$server; exit $$code

xcodeproj: setup ## Generate the Xcode project for iOS (needs XcodeGen)
	@xcodegen generate --quiet

ipa: xcodeproj ## Build the unsigned iPhone and iPad app (needs Xcode)
	@xcodebuild -quiet -project LiquidNFS.xcodeproj -scheme LiquidNFS -configuration Release -destination 'generic/platform=iOS' \
		-derivedDataPath build/ios MARKETING_VERSION=$(VERSION) CODE_SIGNING_ALLOWED=NO build
	@rm -rf build/Payload $(IPA) && mkdir -p build/Payload dist
	@cp -R build/ios/Build/Products/Release-iphoneos/LiquidNFS.app build/Payload/
	@# An ad hoc signature carries the app group, or sideloading tools would leave it out and the Files extension with it.
	@for name in Files Widgets; do codesign --force --sign - --entitlements build/iOS/$$name.entitlements build/Payload/LiquidNFS.app/PlugIns/$$name.appex || exit 1; done
	@codesign --force --sign - --entitlements build/iOS/App.entitlements build/Payload/LiquidNFS.app
	@cd build && zip -qry ../$(IPA) Payload
	@echo "→ $(IPA)"

SIMULATOR ?= iPhone 17 Pro
ios-sim: xcodeproj ## Run the iOS app in the simulator with made-up shares
	@xcrun simctl boot "$(SIMULATOR)" 2>/dev/null || true
	@xcodebuild -quiet -project LiquidNFS.xcodeproj -scheme LiquidNFS -destination 'platform=iOS Simulator,name=$(SIMULATOR)' -derivedDataPath build/ios build
	@xcrun simctl install "$(SIMULATOR)" build/ios/Build/Products/Debug-iphonesimulator/LiquidNFS.app
	@SIMCTL_CHILD_LIQUIDNFS_DEMO=1 xcrun simctl launch "$(SIMULATOR)" dev.liquidnfs.app

clean: ## Delete everything built
	@rm -rf .build build dist LiquidNFS.xcodeproj
