# Port: telltale/Makefile, build and test recipes.
.PHONY: build test test-suite clean snapshots
LEAK_CHECK := $(CURDIR)/../tools/check_no_temp_leaks.sh
TEMP_NAMES := (^|_)tripwire[-_]
PROJECT_TMPDIR := $(CURDIR)/.build/tmp/
build:
	@mkdir -p "$(PROJECT_TMPDIR)"; TMPDIR="$(PROJECT_TMPDIR)" "$(LEAK_CHECK)" --names '$(TEMP_NAMES)' swift build -Xswiftc -warnings-as-errors
test:
	@mkdir -p "$(PROJECT_TMPDIR)"; umask 077; TMPDIR="$(PROJECT_TMPDIR)" "$(LEAK_CHECK)" --names '$(TEMP_NAMES)' $(MAKE) --no-print-directory test-suite
test-suite:
	swift test -Xswiftc -warnings-as-errors
	@set -e; for script in Tests/ReleaseChecks/*.sh; do echo "== $$script"; "$$script"; done
clean:
	rm -rf .build build

snapshots:
	@"$(LEAK_CHECK)" --sweep-only --names '$(TEMP_NAMES)' Tests/Snapshots/build.sh

SIGN_IDENTITY ?= CodexBar Local
export SIGN_IDENTITY
.PHONY: signing-preflight release release-bundle
signing-preflight:
	@tools/resolve_signing_identity.sh "$$SIGN_IDENTITY"
release:
	@set -e; identity=$$(tools/resolve_signing_identity.sh "$$SIGN_IDENTITY"); mkdir -p "$(PROJECT_TMPDIR)"; \
		TMPDIR="$(PROJECT_TMPDIR)" "$(LEAK_CHECK)" --names '$(TEMP_NAMES)' $(MAKE) --no-print-directory release-bundle SIGN_IDENTITY="$$identity"
release-bundle:
	@set -e; identity=$$(tools/resolve_signing_identity.sh "$$SIGN_IDENTITY"); \
		swift build -c release --product Tripwire -Xswiftc -warnings-as-errors; \
		if [ -e "build/release/Tripwire.app" ]; then rm -r -- "build/release/Tripwire.app"; fi; \
		mkdir -p "build/release/Tripwire.app/Contents/MacOS" "build/release/Tripwire.app/Contents/Resources"; \
		app_tmp=$$(mktemp "build/release/Tripwire.app/Contents/MacOS/.Tripwire.XXXXXX"); \
		cp -p "$$(swift build -c release -Xswiftc -warnings-as-errors --show-bin-path)/Tripwire" "$$app_tmp"; \
		mv "$$app_tmp" "build/release/Tripwire.app/Contents/MacOS/Tripwire"; \
		cp Resources/Info.plist "build/release/Tripwire.app/Contents/Info.plist"; \
		cp Resources/AppIcon.icns "build/release/Tripwire.app/Contents/Resources/AppIcon.icns"; \
		codesign --force --sign "$$identity" --timestamp=none "build/release/Tripwire.app"; \
		codesign --verify --strict "build/release/Tripwire.app"

.PHONY: install deploy
install deploy:
	node ../tools/deploy_tripwire.mjs
