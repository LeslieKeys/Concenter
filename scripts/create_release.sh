#!/usr/bin/env bash
set -euo pipefail

# Automatically creates a bilingual (CN + EN) Gitea Release for the current HEAD commit.
# Uses macOS Keychain / git credential helper for authentication against origin.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

REMOTE_URL="$(git remote get-url origin)"
SCHEME="$(echo "$REMOTE_URL" | sed -E 's#^([a-zA-Z]+)://.*#\1#')"
HOST_PORT="$(echo "$REMOTE_URL" | sed -E 's#^[a-zA-Z]+://([^/]+)/.*#\1#')"
REPO_PATH="$(echo "$REMOTE_URL" | sed -E 's#^[a-zA-Z]+://[^/]+/(.+)$#\1#' | sed 's/\.git$//')"

# Resolve credentials via git credential fill (no hardcoded tokens)
CRED_OUT="$(printf "protocol=%s\nhost=%s\n\n" "$SCHEME" "$HOST_PORT" | git credential fill 2>/dev/null || true)"
GIT_USER="$(echo "$CRED_OUT" | awk -F= '$1=="username"{print substr($0, index($0,"=")+1); exit}')"
GIT_PASS="$(echo "$CRED_OUT" | awk -F= '$1=="password"{print substr($0, index($0,"=")+1); exit}')"

if [[ -z "${GIT_USER}" || -z "${GIT_PASS}" ]]; then
  echo "Skipping auto-release: no git credentials found for ${SCHEME}://${HOST_PORT}" >&2
  exit 0
fi

CUSTOM_CN="${1:-}"
CUSTOM_EN="${2:-}"

PAYLOAD_FILE="$(mktemp)"
trap 'rm -f "$PAYLOAD_FILE"' EXIT

python3 - "$ROOT_DIR" "$CUSTOM_CN" "$CUSTOM_EN" "$PAYLOAD_FILE" <<'PY'
import json, re, subprocess, sys

root, custom_cn, custom_en, out_file = sys.argv[1:5]

def sh(cmd):
    return subprocess.check_output(cmd, cwd=root, text=True).strip()

proj_text = open(f"{root}/Concenter.xcodeproj/project.xcproj", encoding="utf-8").read()
ver_m = re.search(r'"MARKETING_VERSION"\s*:\s*"([^"]+)"', proj_text)
bld_m = re.search(r'"CURRENT_PROJECT_VERSION"\s*:\s*"([^"]+)"', proj_text)
version = ver_m.group(1) if ver_m else "1.2.0"
build = bld_m.group(1) if bld_m else "0"

sha = sh(["git", "rev-parse", "HEAD"])
short_sha = sha[:7]
subject = sh(["git", "log", "-1", "--pretty=%s"])
body_raw = sh(["git", "log", "-1", "--pretty=%b"])
changed = sh(["git", "show", "--stat", "--oneline", "-1"])

tag = f"v{version}-build.{build}-{short_sha}"

cn_section = custom_cn.strip() if custom_cn.strip() else f"- 本次提交：{subject}"
en_section = custom_en.strip() if custom_en.strip() else f"- Commit: {subject}"

notes = f"""## 🇨🇳 更新内容（简体中文）

- **版本**：`{version}`（Build `{build}`）
- **提交**：`{short_sha}`

{cn_section}
{f"\n{body_raw}\n" if body_raw else ""}
---

## 🇺🇸 What's Changed (English)

- **Version**: `{version}` (Build `{build}`)
- **Commit**: `{short_sha}`

{en_section}
{f"\n{body_raw}\n" if body_raw else ""}
<details>
<summary>Changed Files / 变更文件</summary>

```text
{changed}
```
</details>
"""

payload = {
    "tag_name": tag,
    "target_commitish": sha,
    "name": f"Concenter v{version} (Build {build})",
    "body": notes,
    "draft": False,
    "prerelease": False,
}
with open(out_file, "w", encoding="utf-8") as f:
    json.dump(payload, f, ensure_ascii=False)
PY

API_URL="${SCHEME}://${HOST_PORT}/api/v1/repos/${REPO_PATH}/releases"
HTTP_RESP="$(curl -4 -sS --max-time 25 -w "\n%{http_code}" \
  -u "${GIT_USER}:${GIT_PASS}" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json" \
  -X POST \
  --data-binary "@${PAYLOAD_FILE}" \
  "$API_URL")"

HTTP_CODE="$(echo "$HTTP_RESP" | tail -n 1)"
HTTP_BODY="$(echo "$HTTP_RESP" | sed '$d')"

if [[ "$HTTP_CODE" -ge 200 && "$HTTP_CODE" -lt 300 ]]; then
  echo "Release created successfully (HTTP $HTTP_CODE)."
  RELEASE_ID="$(python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); print(d.get("id",""))' <<< "$HTTP_BODY" 2>/dev/null || true)"
  RELEASE_URL="$(python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); print(d.get("html_url",""))' <<< "$HTTP_BODY" 2>/dev/null || true)"
  echo "Release URL: ${RELEASE_URL}"

  IPA_PATH="${IPA_PATH:-$ROOT_DIR/build/iOS27/Concenter.ipa}"
  if [[ -n "$RELEASE_ID" && -f "$IPA_PATH" ]]; then
    read -r EXPECTED_VER EXPECTED_BLD ASSET_NAME <<< "$(python3 - "$ROOT_DIR" <<'PY'
import re, sys
text = open(f"{sys.argv[1]}/Concenter.xcodeproj/project.xcproj", encoding="utf-8").read()
ver = (re.search(r'"MARKETING_VERSION"\s*:\s*"([^"]+)"', text) or [None, "1.2.0"])[1]
bld = (re.search(r'"CURRENT_PROJECT_VERSION"\s*:\s*"([^"]+)"', text) or [None, "0"])[1]
print(f"{ver} {bld} Concenter-v{ver}-build.{bld}.ipa")
PY
)"
    IPA_VER="$(unzip -p "$IPA_PATH" Payload/Concenter.app/Info.plist 2>/dev/null | plutil -extract CFBundleShortVersionString raw - 2>/dev/null || true)"
    IPA_BLD="$(unzip -p "$IPA_PATH" Payload/Concenter.app/Info.plist 2>/dev/null | plutil -extract CFBundleVersion raw - 2>/dev/null || true)"
    if [[ "$IPA_VER" != "$EXPECTED_VER" || "$IPA_BLD" != "$EXPECTED_BLD" ]]; then
      echo "Skipping IPA attachment: IPA version (${IPA_VER:-unknown} build ${IPA_BLD:-unknown}) does not match project (${EXPECTED_VER} build ${EXPECTED_BLD}). Rebuild with ./scripts/build_ipa.sh first." >&2
    else
      UPLOAD_URL="${SCHEME}://${HOST_PORT}/api/v1/repos/${REPO_PATH}/releases/${RELEASE_ID}/assets?name=${ASSET_NAME}"
      UPLOAD_RESP="$(curl -4 -sS --max-time 120 -w "\n%{http_code}" \
        -u "${GIT_USER}:${GIT_PASS}" \
        -H "Accept: application/json" \
        -X POST \
        -F "attachment=@${IPA_PATH}" \
        "$UPLOAD_URL")"
      UPLOAD_CODE="$(echo "$UPLOAD_RESP" | tail -n 1)"
      UPLOAD_BODY="$(echo "$UPLOAD_RESP" | sed '$d')"
      if [[ "$UPLOAD_CODE" -ge 200 && "$UPLOAD_CODE" -lt 300 ]]; then
        DL_URL="$(python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); print(d.get("browser_download_url",""))' <<< "$UPLOAD_BODY" 2>/dev/null || true)"
        echo "Uploaded IPA asset: ${ASSET_NAME} (HTTP ${UPLOAD_CODE})"
        [[ -n "$DL_URL" ]] && echo "Asset URL: ${DL_URL}"
      else
        echo "IPA asset upload returned HTTP ${UPLOAD_CODE}: ${UPLOAD_BODY}" >&2
        exit 1
      fi
    fi
  else
    echo "Skipping IPA attachment: IPA not found at ${IPA_PATH}" >&2
  fi
else
  echo "Release API returned HTTP $HTTP_CODE: $HTTP_BODY" >&2
  exit 1
fi
