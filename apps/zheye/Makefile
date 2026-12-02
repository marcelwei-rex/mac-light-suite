SWIFT ?= $(if $(wildcard /Library/Developer/CommandLineTools/usr/bin/swift),/Library/Developer/CommandLineTools/usr/bin/swift,swift)
FLAGS := --disable-sandbox

ifneq ($(wildcard /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk),)
export SDKROOT ?= /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk
endif
export CLANG_MODULE_CACHE_PATH := $(CURDIR)/.build/modulecache
export SWIFTPM_MODULECACHE_OVERRIDE := $(CURDIR)/.build/modulecache

.PHONY: build test run app install clean

build:
	$(SWIFT) build $(FLAGS)

test:
	$(SWIFT) run $(FLAGS) TabExplorerTests $(FILTER)

run:
	$(SWIFT) run $(FLAGS) TabExplorer

app:
	bash scripts/build-app.sh

install: app
	bash scripts/install.sh

clean:
	rm -rf .build dist build
