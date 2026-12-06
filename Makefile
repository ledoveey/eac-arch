.PHONY: test lint smoke unit scenarios

test: lint smoke unit scenarios

lint:
	@tests/lint.sh

smoke:
	@tests/smoke.sh

unit:
	@tests/unit.sh

scenarios:
	@tests/check.sh
