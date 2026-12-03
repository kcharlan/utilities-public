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
