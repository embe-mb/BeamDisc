#!/bin/sh
# Serve the three test folders as virtual images; check every file through
# libudfread against the originals.
mkdir -p /tmp/inc/udfread && cp /udf/src/udfread.h /udf/src/blockinput.h /tmp/inc/udfread/ && printf "#define HAVE_PTHREAD_H 1
#define HAVE_UNISTD_H 1
#define HAVE_FCNTL_H 1
#define HAVE_SYS_STAT_H 1
#define _GNU_SOURCE 1
" > /tmp/inc/config.h && gcc -O2 -I/tmp/inc -I/udf/src -DHAVE_CONFIG_H -o /tmp/verify_udf /tests/verify_udf.c $(ls /udf/src/*.c | grep -v udfread-version) -lcurl -lpthread || exit 1
/out/vdisc serve 18770 "/t/DVD_FOLDER_TEST" "/bd" "/t/BD_UPPERCASE_TEST" > /tmp/vd.log 2>&1 &
sleep 2; cat /tmp/vd.log
check() { # n, folder, topdirs
    /tmp/verify_udf http://127.0.0.1:18770/disc/$1.iso 2>/tmp/vol.txt | sort > /tmp/img.txt
    python3 /tests/hash_folder.py "$2" "$3" | sort > /tmp/orig.txt
    awk '{ $1 = toupper($1); print }' /tmp/img.txt | sort > /tmp/img_u.txt
    echo "image $1: $(cat /tmp/vol.txt), files in image: $(wc -l < /tmp/img.txt), in folder: $(wc -l < /tmp/orig.txt), errors: $(grep -c ERROR /tmp/img.txt)"
    if diff -q /tmp/img_u.txt /tmp/orig.txt >/dev/null; then echo "  all names, sizes and contents match"; else echo "  MISMATCH:"; diff /tmp/img_u.txt /tmp/orig.txt | head -10; fi
    cp /tmp/img.txt /tmp/img-$1.txt
}
check 0 /t/DVD_FOLDER_TEST VIDEO_TS,AUDIO_TS
check 1 /bd BDMV,CERTIFICATE
check 2 /t/BD_UPPERCASE_TEST BDMV,CERTIFICATE
echo "== names as libudfread sees them in the upper-cased copy:"
grep -E '/(index|MovieObject)\.bdmv |/STREAM/00800|/PLAYLIST/00001|/CERTIFICATE/id' /tmp/img-2.txt | cut -d' ' -f1
