#!/bin/sh
# Routes `magpie web` through magpie-web.js so magpie-desktop can reuse the session.
if [ -x /bin/aa ]; then
  export BROWSER="${BROWSER:+$BROWSER:}/bin/aa start -b com.huawei.hmos.browser -a MainAbility -U %s"
fi
here=$(cd "$(dirname "$0")" && pwd)
if [ "${1:-}" = web ]; then
  exec "${MAGPIE_BUN:?}" "$here/magpie-web.js" "$@"
fi
exec "${MAGPIE_REAL:?}" "$@"
