# Shortcuts for build.sh. "make" builds the plugin into dist/; JOBS sets the build jobs.

all:
	./build.sh $(if $(JOBS),--jobs $(JOBS))

clean:
	rm -rf build dist archives

.PHONY: all clean
