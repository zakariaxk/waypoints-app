# Build gate and codegen entry points (docs/PLAN.md section 12).
#
#   make build      the only gate: Go build and vet, then the iOS app for the simulator
#   make generate   regenerate ios/Waypoints.xcodeproj from ios/project.yml
#   make run        build, install, and launch in the iPhone 16 simulator
#   make proto      regenerate wire types (script arrives with W0-B)
#   make bench-local  single-node benchmark (plan 8.3)
#
# The harness (PRD 7.1, tools/dev/):
#   make dev-install          brew install the supabase CLI and nats-server
#   make dev                  local Supabase up, reset and seeded, config files written, gateway running
#   make check-db             supabase/checks.sql; non-zero if any rule prints FAIL
#   make check-rt             server/cmd/rtdebug against a throwaway bench gateway
#   make shot NAME= ARGS=     launch in the simulator with ARGS and save .build/shots/NAME.png
#   make drive ROUTE=         feed the simulator a moving location along tools/dev/routes/ROUTE.txt
#
# Tests (PRD 7.5). `make test` is the gate together with `make build`:
#   make test-go     go test -race in every Go module
#   make test-ios    Swift Testing suites in ios/Packages/WaypointsKit/Tests on the simulator
#   make test-ios-live  the same with the local stack (make dev) exposed to live suites
#   make test-ui     every screen in tools/test/screens.json opens and passes its spec; .build/ui-shots
#   make test-site   site/ pages: links, assets, required markup
#   make cover       coverage for Go and Swift into .build/coverage

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

GO_MODULES   := server tools/catalog tools/guides
# Under ~/Library, not ~/Documents: the simulator cannot load test bundles from a privacy-protected
# folder. The app and the package tests build into separate trees sharing one package checkout.
DERIVED_DATA := $(HOME)/Library/Developer/Xcode/DerivedData/Waypoints
TEST_DERIVED := $(HOME)/Library/Developer/Xcode/DerivedData/Waypoints-tests
PACKAGES     := $(HOME)/Library/Developer/Xcode/DerivedData/Waypoints-packages
DESTINATION  := generic/platform=iOS Simulator
SIMULATOR    ?= iPhone 16
BUNDLE_ID    := app.waypoints.ios
CONFIG       := ios/App/Config.xcconfig
CATALOG      := ios/App/Resources/catalog.sqlite.lzfse

.PHONY: build go ios generate run proto clean bench-local bench-cluster bench-matrix bench-delta dev dev-install check-db check-rt shot drive test test-go test-ios test-ui test-site cover packages test-ios-live

build: go ios

go:
	@for dir in $(GO_MODULES); do \
		if [ -f $$dir/go.mod ]; then \
			echo "==> go build and vet in $$dir"; \
			(cd $$dir && go build ./... && go vet ./...); \
		else \
			echo "==> skip $$dir (no go.mod yet)"; \
		fi; \
	done

$(CONFIG):
	cp ios/App/Config.example.xcconfig $@

# The bundled vehicle catalog snapshot (GAR-7), built from tools/catalog's download cache
# when missing. Untracked; delete it to rebuild after editing overrides.csv or supplement.csv.
$(CATALOG):
	@echo "==> catalog snapshot"
	@cd tools/catalog && go run . -cache .cache -out '$(CURDIR)/$(CATALOG)'

# Both DerivedData trees share one package checkout through a SourcePackages symlink.
packages:
	@mkdir -p '$(PACKAGES)'
	@for d in '$(DERIVED_DATA)' '$(TEST_DERIVED)'; do mkdir -p "$$d"; \
		[ -L "$$d/SourcePackages" ] || { rm -rf "$$d/SourcePackages"; ln -s '$(PACKAGES)' "$$d/SourcePackages"; }; done

generate: $(CONFIG) $(CATALOG) packages
	@echo "==> xcodegen generate"
	@cd ios && xcodegen generate --quiet

# Swift 6 language mode turns concurrency diagnostics into errors in every target.
ios: generate
	@echo "==> xcodebuild ($(DESTINATION))"
	@cd ios && ../tools/dev/lock.sh xcodebuild -project Waypoints.xcodeproj -scheme Waypoints \
		-destination '$(DESTINATION)' -derivedDataPath '$(DERIVED_DATA)' \
		-skipPackagePluginValidation COMPILER_INDEX_STORE_ENABLE=NO -quiet build

TEST_DEST   := platform=iOS Simulator,name=$(SIMULATOR)
RESULTS     := $(CURDIR)/.build/results
export DERIVED_DATA PACKAGES

test: test-go test-ios test-ui test-site

test-go:
	@for dir in $(GO_MODULES); do \
		echo "==> go test -race in $$dir"; \
		(cd $$dir && go test -race -count=1 ./...); \
	done

test-ios: generate
	TEST_DERIVED='$(TEST_DERIVED)' SIMULATOR='$(SIMULATOR)' ONLY='$(ONLY)' tools/dev/lock.sh tools/test/ios.sh

# Same, with the live local stack (make dev) exposed to the suites that need it.
test-ios-live:
	@eval "$$(supabase status -o env 2>/dev/null | sed -n 's/^API_URL=/export WAYPOINTS_TEST_SUPABASE_URL=/p; s/^ANON_KEY=/export WAYPOINTS_TEST_SUPABASE_ANON_KEY=/p')"; \
		WAYPOINTS_TEST_GATEWAY_URL=http://127.0.0.1:8080 $(MAKE) --no-print-directory test-ios

test-ui:
	ONLY='$(ONLY)' SIMULATOR='$(SIMULATOR)' BUNDLE_ID='$(BUNDLE_ID)' tools/dev/lock.sh tools/test/ui.sh

test-site:
	python3 tools/test/site.py

cover:
	@mkdir -p .build/coverage
	@for dir in $(GO_MODULES); do \
		(cd $$dir && go test -count=1 -coverprofile='$(CURDIR)/.build/coverage/'$$(basename $$dir).out ./... >/dev/null && \
		go tool cover -func='$(CURDIR)/.build/coverage/'$$(basename $$dir).out | tail -1 | sed "s|^|$$dir |"); \
	done
	@TEST_DERIVED='$(TEST_DERIVED)' tools/test/ios-cover.sh | tee .build/coverage/ios.txt

# The whole recipe holds the lock: a bare install kills an app another agent is testing.
run: generate
	@tools/dev/lock.sh bash -c "cd ios && xcodebuild -project Waypoints.xcodeproj -scheme Waypoints \
		-destination 'platform=iOS Simulator,name=$(SIMULATOR)' -derivedDataPath '$(DERIVED_DATA)' -skipPackagePluginValidation COMPILER_INDEX_STORE_ENABLE=NO -quiet build \
		&& (xcrun simctl boot '$(SIMULATOR)' 2>/dev/null || true) && open -a Simulator \
		&& xcrun simctl install '$(SIMULATOR)' '$(DERIVED_DATA)/Build/Products/Debug-iphonesimulator/Waypoints.app' \
		&& xcrun simctl launch '$(SIMULATOR)' $(BUNDLE_ID)"

proto:
	@if [ -x tools/proto.sh ]; then tools/proto.sh; else echo "tools/proto.sh not present yet (W0-B)"; exit 1; fi

# Benchmark I on this machine (plan 8.3). Writes bench/results and docs/BENCHMARKS.md.
bench-local:
	bench/run-local.sh

# Benchmark II: two nodes and NATS on this machine (needs nats-server).
bench-cluster:
	bench/run-cluster.sh

# Benchmark III: the plan 8.1 target matrix on this machine, labelled loopback.
bench-matrix:
	bench/run-matrix.sh

# PERF-5: one node against two over NATS, alternated.
bench-delta:
	bench/run-delta.sh

# W8-2: Release archive for App Store Connect. Config.xcconfig must point at the hosted
# backend and set LINK_HOST (docs/APP_STORE.md, Release build). Signing uses the team in
# Xcode's accounts; pass DEVELOPMENT_TEAM=<id> if the project does not set one.
# `make screenshots` runs tools/screenshots/shots.sh (CMP-7) into .build/screenshots.
.PHONY: archive screenshots
ARCHIVE := $(CURDIR)/.build/Waypoints.xcarchive
archive: generate
	@echo "==> xcodebuild archive (Release)"
	@cd ios && xcodebuild -project Waypoints.xcodeproj -scheme Waypoints -configuration Release \
		-destination 'generic/platform=iOS' -derivedDataPath '$(DERIVED_DATA)' \
		-archivePath '$(ARCHIVE)' -skipPackagePluginValidation COMPILER_INDEX_STORE_ENABLE=NO -allowProvisioningUpdates \
		$(if $(DEVELOPMENT_TEAM),DEVELOPMENT_TEAM=$(DEVELOPMENT_TEAM)) -quiet archive
	@echo "==> $(ARCHIVE)"

screenshots:
	tools/dev/lock.sh tools/screenshots/shots.sh

# Optional knobs for the harness scripts (empty means the script's default).
export SPEED INTERVAL WAIT BUILD LOCATION TICK

dev-install:
	brew install supabase/tap/supabase nats-server

dev:
	tools/dev/dev.sh

check-db:
	tools/dev/check-db.sh

check-rt:
	ARGS='$(ARGS)' tools/dev/check-rt.sh

shot:
	NAME='$(NAME)' ARGS='$(ARGS)' SIMULATOR='$(SIMULATOR)' BUNDLE_ID='$(BUNDLE_ID)' DERIVED_DATA='$(DERIVED_DATA)' tools/dev/lock.sh tools/dev/shot.sh

drive:
	ROUTE='$(ROUTE)' SIMULATOR='$(SIMULATOR)' BUNDLE_ID='$(BUNDLE_ID)' tools/dev/lock.sh tools/dev/drive.sh

clean:
	rm -rf '$(DERIVED_DATA)' '$(TEST_DERIVED)' ios/Waypoints.xcodeproj
