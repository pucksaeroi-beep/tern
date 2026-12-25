# Tern — build with the Xcode Command Line Tools (swiftc), no Xcode project needed.
APP      := Tern
VERSION  := $(shell cat VERSION)
BUILD    := .build
BUNDLE   := $(BUILD)/$(APP).app
SDK      := $(shell xcrun --sdk macosx --show-sdk-path)
SWIFTC   := xcrun swiftc -sdk $(SDK) -target arm64-apple-macos11.3
FLAGS    := -O -whole-module-optimization
FRAMEWORKS := -framework AppKit -framework WebKit -framework AVFoundation -framework Network -framework LocalAuthentication -framework CoreImage -lsqlite3

# Sign with the owner's self-signed identity when it exists, so the Keychain keeps trusting new builds;
# anyone else building from source gets an ad-hoc signature.
SIGN := $(shell security find-identity -p codesigning 2>/dev/null | grep -q '"Local Mac Apps Code Signing"' && echo "Local Mac Apps Code Signing" || echo -)

CORE := $(wildcard Sources/Core/*.swift)
APPSRC := $(wildcard Sources/App/*.swift)

.PHONY: all app run demo test bench clean icon dist release install

all: app

app: $(BUNDLE)

$(BUNDLE): $(CORE) $(APPSRC) $(wildcard Resources/web/*) $(wildcard Resources/web/vendor/*) Resources/Info.plist VERSION build/icon.icns
	@mkdir -p $(BUNDLE)/Contents/MacOS $(BUNDLE)/Contents/Resources
	$(SWIFTC) $(FLAGS) $(CORE) $(APPSRC) $(FRAMEWORKS) -o $(BUNDLE)/Contents/MacOS/$(APP)
	@sed 's/__VERSION__/$(VERSION)/g' Resources/Info.plist > $(BUNDLE)/Contents/Info.plist
	@rm -rf $(BUNDLE)/Contents/Resources/web && cp -R Resources/web $(BUNDLE)/Contents/Resources/web
	@cp build/icon.icns $(BUNDLE)/Contents/Resources/icon.icns
	@codesign --force --deep --sign "$(SIGN)" $(BUNDLE) 2>/dev/null
	@echo "built $(BUNDLE) $(VERSION)"

run: app
	$(BUNDLE)/Contents/MacOS/$(APP)

# Demo data in a throwaway profile (used for README screenshots)
demo: app
	TERN_DEMO=1 TERN_USER_DATA=$(BUILD)/demo-profile $(BUNDLE)/Contents/MacOS/$(APP)

test:
	@mkdir -p $(BUILD)
	$(SWIFTC) $(CORE) Tests/main.swift -o $(BUILD)/tern-tests
	$(BUILD)/tern-tests

# Speed of the window itself (launch, new tab, tab switch, typing) in a throwaway profile
bench: app
	node scripts/bench.mjs

icon:
	npx electron@39 scripts/render-icon.cjs

dist: app
	@rm -rf release && mkdir -p release
	@cp -R $(BUNDLE) release/$(APP).app

release: test dist
	node scripts/release.mjs

install: dist
	-osascript -e 'quit app "$(APP)"' 2>/dev/null; sleep 1
	rm -rf /Applications/$(APP).app && cp -R release/$(APP).app /Applications/
	@echo "installed /Applications/$(APP).app"

clean:
	rm -rf $(BUILD) release
