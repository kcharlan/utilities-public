# Based on tripwire/Makefile. Keep synthetic homes in private OS temporary space.
.PHONY: build test test-suite release test-recovery recovery-suite test-transfer transfer-suite workbook-suite transfer-preview transfer
CHECK = ../tools/check_no_temp_leaks.sh --names '(^|_)diskwear[-_]'
build:
	@$(CHECK) swift build -Xswiftc -warnings-as-errors
.PHONY: install deploy
install deploy:
	@node ../tools/deploy_diskwear.mjs
.PHONY: signing-preflight release-bundle snapshots
export SIGN_IDENTITY ?= CodexBar Local
signing-preflight:
	@bash Packaging/resolve_signing_identity.sh "$$SIGN_IDENTITY" >/dev/null
release: signing-preflight
	@$(CHECK) $(MAKE) --no-print-directory release-bundle
release-bundle:
	@set -e; identity=$$(bash Packaging/resolve_signing_identity.sh "$$SIGN_IDENTITY"); \
		swift build -c release -Xswiftc -warnings-as-errors; \
		zsh Packaging/package.zsh build/release "$$identity"
snapshots:
	@set -e; umask 077; home=$$(mktemp -d "$${TMPDIR%/}/diskwear-previews.XXXXXX"); \
		trap 'rm -rf -- "$$home"' EXIT; \
		DISKWEAR_PREVIEWS="$$home" $(CHECK) swift test -Xswiftc -warnings-as-errors --filter renderWindows; \
		echo "$$home"; trap - EXIT
test:
	@umask 077; $(CHECK) $(MAKE) --no-print-directory test-suite
test-suite:
	swift build -Xswiftc -warnings-as-errors
	swift test -Xswiftc -warnings-as-errors
	zsh Tests/ReleaseChecks/commands.zsh
	zsh Tests/ReleaseChecks/schedule.zsh
	$(MAKE) --no-print-directory workbook-suite
	zsh Tests/Browser/reports.zsh
.PHONY: test-schedule schedule-suite
test-schedule:
	@umask 077; $(CHECK) $(MAKE) --no-print-directory schedule-suite
schedule-suite:
	swift build -Xswiftc -warnings-as-errors
	swift test -Xswiftc -warnings-as-errors --filter 'ScheduleTests|DeliveryTests|launchDoesNotCapture'
	zsh Tests/ReleaseChecks/schedule.zsh
.PHONY: test-reports reports-suite
test-reports:
	@umask 077; $(CHECK) $(MAKE) --no-print-directory reports-suite
reports-suite:
	swift build -Xswiftc -warnings-as-errors
	swift test -Xswiftc -warnings-as-errors --filter ReportingTests
	zsh Tests/Browser/reports.zsh
test-transfer:
	@umask 077; $(CHECK) $(MAKE) --no-print-directory transfer-suite
transfer-suite:
	swift test -Xswiftc -warnings-as-errors --filter TransferTests
	$(MAKE) --no-print-directory workbook-suite
workbook-suite:
	cd Tools/LegacyTransfer && ../../$(CHECK) swift test -Xswiftc -warnings-as-errors
	zsh Tests/ReleaseChecks/transfer.zsh
transfer-preview:
	@umask 077; cd Tools/LegacyTransfer && ../../$(CHECK) swift run LegacyTransfer preview
transfer:
	@umask 077; cd Tools/LegacyTransfer && ../../$(CHECK) swift run LegacyTransfer transfer
test-recovery:
	@umask 077; $(CHECK) $(MAKE) --no-print-directory recovery-suite
recovery-suite:
	swift build -Xswiftc -warnings-as-errors
	swift test -Xswiftc -warnings-as-errors --filter 'RecoveryTests|LogTests'
	zsh Tests/ReleaseChecks/commands.zsh
