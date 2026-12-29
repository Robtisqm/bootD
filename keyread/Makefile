CC ?= arm-linux-gnueabihf-gcc
CFLAGS ?= -O2 -Wall -Wextra -static

keyread: keyread.c
	$(CC) $(CFLAGS) -o $@ $<

clean:
	rm -f keyread

.PHONY: clean
