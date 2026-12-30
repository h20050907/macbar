CC     = clang
SWIFTC = swiftc

.PHONY: all clean

all: macbar fanctl

smc.o: smc.c smc.h
	$(CC) -O2 -c smc.c -o smc.o

macbar: macbar.swift smc.o bridging-header.h
	$(SWIFTC) -import-objc-header bridging-header.h smc.o macbar.swift -O -o macbar

fanctl: fanctl.c
	$(CC) -O2 -framework IOKit fanctl.c -o fanctl

clean:
	rm -f smc.o macbar fanctl
