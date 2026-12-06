.PHONY: test lint smoke

test: lint smoke

lint:
	@tests/lint.sh

smoke:
	@tests/smoke.sh
