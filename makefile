ZOFNAME := GrabClipboardAsync
COMINCLUDE := -I ../../common
CC_x64 := x86_64-w64-mingw32-gcc

all:
	$(CC_x64) -o $(ZOFNAME).x64.o $(COMINCLUDE) -Os -c Entry.c
	mkdir -p ../../bin/$(ZOFNAME)
	mv $(ZOFNAME)*.o ../../bin/$(ZOFNAME)
