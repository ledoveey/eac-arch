.PHONY: test lint smoke unit scenarios setup

test: lint smoke unit scenarios setup

lint:
	@tests/lint.sh

smoke:
	@tests/smoke.sh

unit:
	@tests/unit.sh

scenarios:
	@tests/check.sh

setup:
	@tests/setup.sh
