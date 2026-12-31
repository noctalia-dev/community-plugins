# Builds the frame renderer into the plugin's bin/ directory, next to this
# native/ folder. service.luau runs `make -C native` on first use.
BIN     := ../bin/cava-spectrum
CFLAGS  ?= -O2 -g
CFLAGS  += -Wall -Wextra -std=gnu11
LDLIBS  += -lm

all: $(BIN)

$(BIN): spectrumd.c
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -o $@ $< $(LDLIBS)

clean:
	rm -f $(BIN)

.PHONY: all clean
