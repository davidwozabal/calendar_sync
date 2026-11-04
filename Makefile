# CalendarSync – build without Xcode (Command Line Tools are enough)
.PHONY: all build test app install run clean uninstall

all: app

build:
	swift build

test:
	swift run calsync-tests

app:
	scripts/build-app.sh

install: app
	@pkill -x CalendarSync >/dev/null 2>&1 || true
	rm -rf /Applications/CalendarSync.app
	cp -R build/CalendarSync.app /Applications/CalendarSync.app
	@echo "Installed /Applications/CalendarSync.app"
	@echo "Optional CLI symlink:  ln -sf /Applications/CalendarSync.app/Contents/MacOS/calsync /usr/local/bin/calsync"

run: app
	open build/CalendarSync.app

uninstall:
	@pkill -x CalendarSync >/dev/null 2>&1 || true
	rm -rf /Applications/CalendarSync.app

clean:
	rm -rf .build build
