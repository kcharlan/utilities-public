# Based on tripwire/Makefile. Keep synthetic homes in private OS temporary space.
.PHONY: build test test-suite release test-recovery recovery-suite
CHECK = ../tools/check_no_temp_leaks.sh --names '(^|_)diskwear[-_]'
build:
	@$(CHECK) swift build -Xswiftc -warnings-as-errors
release:
	@$(CHECK) swift build -c release -Xswiftc -warnings-as-errors
test:
	@umask 077; $(CHECK) $(MAKE) --no-print-directory test-suite
test-suite:
	swift build -Xswiftc -warnings-as-errors
	swift test -Xswiftc -warnings-as-errors
	zsh Tests/ReleaseChecks/commands.zsh
test-recovery:
	@umask 077; $(CHECK) $(MAKE) --no-print-directory recovery-suite
recovery-suite:
	swift build -Xswiftc -warnings-as-errors
	swift test -Xswiftc -warnings-as-errors --filter 'RecoveryTests|LogTests'
	zsh Tests/ReleaseChecks/commands.zsh
