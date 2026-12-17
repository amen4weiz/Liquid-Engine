#!/bin/sh
[ "$#" = 1 ] || exit 21
[ "$(stat -f %p .)" = "40700" ] || exit 21
[ "$HOME" = "$TMPDIR" ] || exit 21
case "$1" in
login)
  printf '%s\r\n' 'Use the Steam Mobile App'
  i=0
  while [ "$i" -lt 29 ]; do printf '%58s\r\n' ' '; i=$((i + 1)); done
  printf '%s' 'SESSION {"username":"synthetic","token":"fake"}'
  ;;
favorites|subscriptions)
  IFS= read -r line || exit 21
  case "$line" in
    *expired*) exit 20;;
    *denied*) exit 21;;
    *partial*) exit 22;;
    *malformed*) printf 'IDS ["8", "00001"]\n';;
    *missing*) exit 0;;
    *sleep*) exec /bin/sleep 10;;
    *synthetic*) if [ "$1" = subscriptions ]; then printf 'IDS ["123", "456","123"]\n'; else printf 'IDS []\n'; fi;;
    *) exit 12;;
  esac ;;
*) exit 12;;
esac
