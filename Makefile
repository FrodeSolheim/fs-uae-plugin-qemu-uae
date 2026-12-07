# Shortcuts for build.sh. "make" builds the plugin into dist/QEMU-UAE; JOBS sets the build jobs.

all:
	./build.sh $(if $(JOBS),--jobs $(JOBS))

clean:
	rm -rf build dist

.PHONY: all clean
