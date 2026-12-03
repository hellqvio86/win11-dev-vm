#!/usr/bin/env bash
set -euo pipefail
# Never enable xtrace around secret handling.
{ set +x; } 2>/dev/null

UNATTEND_XML="${1:?Usage: render-unattend.sh <autounattend.xml>}"

if [[ ! -f "$UNATTEND_XML" ]]; then
  echo "Error: Template XML not found: $UNATTEND_XML" >&2
  exit 1
fi

if [[ -z "${DEV_PASSWORD:-}" ]]; then
  echo "Error: DEV_PASSWORD environment variable is not set." >&2
  echo "Export it in your shell (or place it in a gitignored .env file):" >&2
  echo "  export DEV_PASSWORD='...'" >&2
  exit 1
fi

VM_HOSTNAME="${VM_HOSTNAME:-win11-dev}"
if [[ ! "$VM_HOSTNAME" =~ ^[A-Za-z0-9-]{1,15}$ ]]; then
  echo "Error: VM_HOSTNAME must be 1-15 alphanumeric/hyphen characters (got: '$VM_HOSTNAME')." >&2
  exit 1
fi

VM_USER="${VM_USER:-${USER:-admin}}"
if [[ ! "$VM_USER" =~ ^[A-Za-z0-9._-]{1,20}$ ]]; then
  echo "Error: VM_USER must be 1-20 characters matching [A-Za-z0-9._-] (got: '$VM_USER')." >&2
  exit 1
fi

WIN11_UI_LANG="${WIN11_UI_LANG:-en-US}"
WIN11_INPUT_LOCALE="${WIN11_INPUT_LOCALE:-041d:0000041d}"
WIN11_TIMEZONE="${WIN11_TIMEZONE:-W. Europe Standard Time}"
WIN11_EDITION="${WIN11_EDITION:-Windows 11 Pro}"

case "$WIN11_EDITION" in
  "Windows 11 Pro"|"Windows 11 Home"|"Windows 11 Education"|"Windows 11 Enterprise") ;;
  *)
    echo "Error: Unsupported WIN11_EDITION '$WIN11_EDITION'." >&2
    exit 1
    ;;
esac

ENABLE_RDP="${ENABLE_RDP:-1}"
ENABLE_SSH="${ENABLE_SSH:-1}"

# Pass secrets via environment variables (never argv) so ps/proc cannot observe them.
export UNATTEND_XML VM_HOSTNAME VM_USER ENABLE_RDP ENABLE_SSH
export WIN11_UI_LANG WIN11_INPUT_LOCALE WIN11_TIMEZONE WIN11_EDITION
python3 - <<'PYEOF'
import os
import sys
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape

xml_path = os.environ["UNATTEND_XML"]
dev_pw = os.environ.get("DEV_PASSWORD", "")
win11_key = os.environ.get("WIN11_PRODUCT_KEY", "")
vm_hostname = os.environ.get("VM_HOSTNAME", "win11-dev")
vm_user = os.environ.get("VM_USER", "admin")
ui_lang = os.environ.get("WIN11_UI_LANG", "en-US")
input_locale = os.environ.get("WIN11_INPUT_LOCALE", "041d:0000041d")
timezone = os.environ.get("WIN11_TIMEZONE", "W. Europe Standard Time")
edition = os.environ.get("WIN11_EDITION", "Windows 11 Pro")
enable_rdp = os.environ.get("ENABLE_RDP", "1") == "1"

if not dev_pw:
    print("Error: DEV_PASSWORD is empty.", file=sys.stderr)
    sys.exit(1)

with open(xml_path, "r", encoding="utf-8") as fdesc:
    content = fdesc.read()

content = content.replace("__DEV_PASSWORD__", escape(dev_pw))
content = content.replace("__VM_HOSTNAME__", escape(vm_hostname))
content = content.replace("__VM_USER__", escape(vm_user))
content = content.replace("__WIN11_UI_LANG__", escape(ui_lang))
content = content.replace("__WIN11_INPUT_LOCALE__", escape(input_locale))
content = content.replace("__WIN11_TIMEZONE__", escape(timezone))
content = content.replace("__WIN11_EDITION__", escape(edition))
content = content.replace("__DENY_TS_CONNECTIONS__", "false" if enable_rdp else "true")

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

# Validate that the rendered XML is well-formed before writing.
ET.fromstring(content)

with open(xml_path, "w", encoding="utf-8") as fdesc:
    fdesc.write(content)
PYEOF
