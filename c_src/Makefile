#
# Make priv/trasim_nif.so, trasim_sim runs without it but slower
#
ERL_INCLUDE := $(shell erl -noshell -eval 'io:format("~s/usr/include", [code:root_dir()]), halt().')
CFLAGS = -O3 -fPIC -Wall -Wextra -I$(ERL_INCLUDE)
LDFLAGS = -shared
ifeq ($(shell uname -s), Darwin)
LDFLAGS = -bundle -flat_namespace -undefined suppress
endif

all: ../priv/trasim_nif.so

../priv/trasim_nif.so: trasim_nif.c
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $<

clean:
	rm -f ../priv/trasim_nif.so
