.PHONY: build run test clean

build:
	./scripts/build.sh

run:
	./scripts/run.sh

test:
	ctest --test-dir build --output-on-failure

clean:
	rm -rf build
