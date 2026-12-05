# c4oc, assembly edition. `make` from asm/ (or `make -C asm`).
#
#   build/client.wasm   the browser client, from client.wat (wabt)
#   build/c4oc          the server, with the whole site incbin'd into it
#
# The paths below can be overridden, e.g. to build against a stub client:
#   make CLIENT_WAT=/tmp/stub/client.wat INDEX_HTML=/tmp/stub/index.html

NASM ?= nasm
LD ?= ld
WAT2WASM ?= wat2wasm

CLIENT_WAT ?= client.wat
INDEX_HTML ?= index.html
SYSCALLS_JS ?= syscalls.js
FONT_WOFF2 ?= assets/GeistPixel-Square.woff2
FAVICON_SVG ?= assets/favicon.svg

.PHONY: all clean

all: build/c4oc

build:
	mkdir -p build

build/client.wasm: $(CLIENT_WAT) | build
	$(WAT2WASM) --enable-all -o $@ $<

build/c4oc.o: server.asm build/client.wasm $(INDEX_HTML) $(SYSCALLS_JS) $(FONT_WOFF2) $(FAVICON_SVG) | build
	$(NASM) -f elf64 \
		-DINDEX_HTML='"$(INDEX_HTML)"' \
		-DSYSCALLS_JS='"$(SYSCALLS_JS)"' \
		-DCLIENT_WASM='"build/client.wasm"' \
		-DFONT_WOFF2='"$(FONT_WOFF2)"' \
		-DFAVICON_SVG='"$(FAVICON_SVG)"' \
		-o $@ server.asm

build/c4oc: build/c4oc.o
	$(LD) -static -o $@ $<
	@echo "built $@ ($$(stat -c %s $@) bytes of regret)"

clean:
	rm -f build/c4oc build/c4oc.o build/client.wasm
