#!/usr/bin/env bash
set -euo pipefail

UNATTEND_XML="${1:?Usage: render-unattend.sh <autounattend.xml>}"

if [[ -z "${DEV_PASSWORD:-}" ]]; then
  echo "Error: DEV_PASSWORD environment variable is not set." >&2
  echo "Export it in your shell (or place it in a gitignored .env file):" >&2
  echo "  export DEV_PASSWORD='...'" >&2
  exit 1
fi

WIN11_KEY="${WIN11_PRODUCT_KEY:-}"

python3 - "$UNATTEND_XML" "$DEV_PASSWORD" "$WIN11_KEY" <<'PYEOF'
import sys
from xml.sax.saxutils import escape

xml_path, dev_pw, win11_key = sys.argv[1], sys.argv[2], sys.argv[3]
with open(xml_path, "r", encoding="utf-8") as fdesc:
    content = fdesc.read()

content = content.replace("__DEV_PASSWORD__", escape(dev_pw))
if win11_key:
    key_xml = (
        "<ProductKey>\n"
        f"          <Key>{escape(win11_key)}</Key>\n"
        "          <WillShowUI>OnError</WillShowUI>\n"
        "        </ProductKey>"
    )
else:
    key_xml = ""

content = content.replace("<!-- __PRODUCT_KEY_BLOCK__ -->", key_xml)

with open(xml_path, "w", encoding="utf-8") as fdesc:
    fdesc.write(content)
PYEOF
