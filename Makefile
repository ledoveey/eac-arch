# SPDX-License-Identifier: GPL-3.0-or-later

PREFIX ?= /usr
DESTDIR ?=
BINDIR = $(DESTDIR)$(PREFIX)/bin
LIBDIR = $(DESTDIR)$(PREFIX)/lib/eac-arch
SHAREDIR = $(DESTDIR)$(PREFIX)/share/eac-arch
DOCDIR = $(DESTDIR)$(PREFIX)/share/doc/eac-arch
LICENSEDIR = $(DESTDIR)$(PREFIX)/share/licenses/eac-arch

.PHONY: test lint smoke unit scenarios test-setup install uninstall

test: lint smoke unit scenarios test-setup

lint:
	@tests/lint.sh

smoke:
	@tests/smoke.sh

unit:
	@tests/unit.sh

scenarios:
	@tests/check.sh

test-setup:
	@tests/setup.sh

install:
	install -Dm755 bin/eac-arch $(BINDIR)/eac-arch
	install -d $(LIBDIR)/detect $(LIBDIR)/setup $(SHAREDIR)/quirks
	install -m644 lib/*.sh $(LIBDIR)/
	install -m644 lib/detect/*.sh $(LIBDIR)/detect/
	install -m644 lib/setup/*.sh $(LIBDIR)/setup/
	install -m644 share/quirks/*.conf $(SHAREDIR)/quirks/
	install -Dm644 README.md $(DOCDIR)/README.md
	install -Dm644 CHANGELOG.md $(DOCDIR)/CHANGELOG.md
	install -Dm644 docs/known-issues.md $(DOCDIR)/known-issues.md
	install -Dm644 LICENSE $(LICENSEDIR)/LICENSE

uninstall:
	rm -f $(BINDIR)/eac-arch
	rm -rf $(LIBDIR) $(SHAREDIR) $(DOCDIR) $(LICENSEDIR)
