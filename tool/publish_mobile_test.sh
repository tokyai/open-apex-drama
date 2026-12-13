#!/usr/bin/env bash
# 作者：SHIXIAOYANG，2026/12/13。只发布本次手动构建的移动端测试包。
set -euo pipefail

# 明确限制目标仓库，防止 gh 自动选择 fork 的上游。
if [[ "$GITHUB_REPOSITORY" != 'tokyai/open-apex-drama' ]]; then
  echo '拒绝向其他仓库发布测试包' >&2
  exit 1
fi

# 先验证本平台产物，再创建预发布。两端构建都失败时不会留下空版本。
version=$(awk -F'[ +]+' '/^version:/ {print $2; exit}' pubspec.yaml)
if [[ -z "$version" || $# -eq 0 ]]; then
  echo '缺少应用版本或测试包' >&2
  exit 1
fi
for package in "$@"; do
  if [[ ! -s "$package" ]]; then
    echo "找不到测试包或文件为空：$package" >&2
    exit 1
  fi
done

# run_id 在重跑时不变，且 mobile-test- 前缀不会触发正式发版工作流。
tag="mobile-test-${GITHUB_RUN_ID}"
run_url="${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"
notes="[构建 #${GITHUB_RUN_NUMBER}]($run_url) · 提交 ${GITHUB_SHA:0:7}

各平台构建成功后独立上传。Android 使用测试签名，iOS 为未签名 IPA，需自行签名安装。"

# 两端可能同时查到版本不存在。创建失败时再次确认同一版本，其他错误照常终止。
if ! gh release view "$tag" --repo "$GITHUB_REPOSITORY" >/dev/null 2>&1; then
  gh release create "$tag" --repo "$GITHUB_REPOSITORY" --target "$GITHUB_SHA" \
    --prerelease --latest=false --title "ApexDrama v$version · 移动测试 #$GITHUB_RUN_NUMBER" \
    --notes "$notes" || gh release view "$tag" --repo "$GITHUB_REPOSITORY" >/dev/null
fi

# 校验发布目标。重跑只补缺失或上传中断的文件，避免先删掉已可下载的包。
release=$(gh release view "$tag" --repo "$GITHUB_REPOSITORY" \
  --json isPrerelease,targetCommitish,assets \
  --jq 'if .isPrerelease then .targetCommitish, (.assets[] | select(.state == "uploaded") | .name) else empty end')
if [[ "${release%%$'\n'*}" != "$GITHUB_SHA" ]]; then
  echo "测试版 $tag 与当前提交不符，停止上传" >&2
  exit 1
fi
for package in "$@"; do
  if ! grep -Fxq "${package##*/}" <<< "$release"; then
    gh release upload "$tag" "$package" --repo "$GITHUB_REPOSITORY" --clobber
  fi
done
echo "[下载测试包](${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/releases/tag/$tag)" >> "$GITHUB_STEP_SUMMARY"
