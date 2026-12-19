#!/bin/sh
# What setup.sh's machine finds at http://10.0.2.100/: QEMU runs this for
# each TCP connection to that address, with the connection on standard
# input and output, as the Rose boot tests' scripts/http-fixture.sh.
#
# It answers GET /NAME with the file NAME of the site directory, the
# first argument, and anything else with 404.  NAME is a plain file
# name: letters, digits, dot, dash and underscore, not starting with a
# dot.

site=$1
CR=$(printf '\r')

read -r method target version || exit 0
while read -r line; do
    line=${line%"$CR"}
    [ -z "$line" ] && break
done

name=${target#/}
case "$name" in
    "" | .* | *[!A-Za-z0-9._-]*)
        name= ;;
esac

if [ "$method" = GET ] && [ -n "$name" ] && [ -f "$site/$name" ]; then
    printf 'HTTP/1.1 200 OK\r\n'
    printf 'Content-Length: %d\r\n' "$(wc -c < "$site/$name")"
    printf 'Connection: close\r\n\r\n'
    cat "$site/$name"
else
    printf 'HTTP/1.1 404 Not Found\r\n'
    printf 'Content-Length: 10\r\n'
    printf 'Connection: close\r\n\r\n'
    printf 'Not found\n'
fi
