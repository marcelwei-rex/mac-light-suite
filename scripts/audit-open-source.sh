#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

GIT_BIN="/Library/Developer/CommandLineTools/usr/bin/git"
[ -x "$GIT_BIN" ] || GIT_BIN="git"

run_selftest() {
  local tmp_repo
  local output
  tmp_repo="$(mktemp -d /tmp/mac-light-audit-selftest.XXXXXX)"
  trap 'rm -rf "$tmp_repo"' EXIT

  # 复制当前仓库到临时目录并初始化独立 Git 索引用于反例测试
  cp -R LICENSE README.md .gitignore Makefile docs scripts "$tmp_repo/"
  mkdir -p "$tmp_repo/apps"
  "$GIT_BIN" -C "$tmp_repo" init -q -b main

  echo "==> [selftest 1/3] 干净基线应通过"
  bash "$tmp_repo/scripts/audit-open-source.sh" >/dev/null

  echo "==> [selftest 2/3] scripts/ 中写入硬编码路径应被拦截"
  printf '#!/bin/bash\necho "%s%s/alice/work"\n' "/" "Users" > "$tmp_repo/scripts/leak-sample.sh"
  if output="$(bash "$tmp_repo/scripts/audit-open-source.sh" 2>&1)"; then
    echo "  [FAIL] scripts/ 漏检硬编码路径"
    exit 1
  fi
  if ! grep -Fq 'scripts/leak-sample.sh:2:' <<< "$output"; then
    printf '  [FAIL] scripts/ 未报告正确的文件行号\n%s\n' "$output"
    exit 1
  fi
  rm -f "$tmp_repo/scripts/leak-sample.sh"

  echo "==> [selftest 3/3] 中文用户名路径应被拦截"
  printf '%s%s/测试用户/桌面\n' "/" "Users" > "$tmp_repo/docs/leak-sample.txt"
  if output="$(bash "$tmp_repo/scripts/audit-open-source.sh" 2>&1)"; then
    echo "  [FAIL] 漏检中文用户名路径"
    exit 1
  fi
  if ! grep -Fq 'docs/leak-sample.txt:1:' <<< "$output"; then
    printf '  [FAIL] 未报告中文用户名路径的正确文件行号\n%s\n' "$output"
    exit 1
  fi

  echo "AUDIT SELFTEST PASSED"
  exit 0
}

if [ "${1:-}" = "--selftest" ]; then
  run_selftest
fi

FAIL=0

pass() { printf "  [PASS] %s\n" "$1"; }
fail() { printf "  [FAIL] %s\n" "$1"; FAIL=1; }

echo "==> mac-light-suite 开源发布合规与隐私自检"

# 1. 必备基础文件
for req in LICENSE README.md .gitignore Makefile docs/architecture.md docs/CODEX_ACCEPTANCE.md; do
  if [ -f "$req" ]; then
    pass "存在 $req"
  else
    fail "缺少必备文件: $req"
  fi
done

# 2. 按 Git 候选文件范围收集待审文件（不在 Git 仓库中时回退 find）
CANDIDATE_FILES=()
if "$GIT_BIN" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  while IFS= read -r -d '' f; do
    [ -f "$f" ] && CANDIDATE_FILES+=("$f")
  done < <("$GIT_BIN" ls-files -z --cached --others --exclude-standard)
else
  while IFS= read -r f; do
    CANDIDATE_FILES+=("${f#./}")
  done < <(
    find . \
      -path "./.git" -prune -o \
      -path "./apps/*/.build" -prune -o \
      -path "./apps/*/build" -prune -o \
      -path "./apps/*/dist" -prune -o \
      -type f -print
  )
fi

TEXT_FILES=()
FORBIDDEN_TEMPLATES=()
STRAY_FILES=()
LARGE_FILES=()

for f in "${CANDIDATE_FILES[@]}"; do
  base="$(basename "$f")"
  case "$base" in
    BinaryTemplates.swift|*.docx|*.xlsx|*.pptx|*.nol|*.ngm|*.nbmx)
      FORBIDDEN_TEMPLATES+=("$f")
      ;;
  esac
  case "$base" in
    preview.png|*.sqlite|*.sqlite-wal|*.sqlite-shm|*.zip|.DS_Store)
      STRAY_FILES+=("$f")
      ;;
  esac
  size_bytes="$(stat -f%z "$f" 2>/dev/null || echo 0)"
  if [ "$size_bytes" -gt 2097152 ]; then
    LARGE_FILES+=("$f ($size_bytes bytes)")
  fi
  case "$base" in
    *.icns|*.png|*.jpg|*.jpeg|*.bin)
      ;;
    *)
      TEXT_FILES+=("$f")
      ;;
  esac
done

# 3. 禁止打包商业模板源码或产物
if [ "${#FORBIDDEN_TEMPLATES[@]}" -gt 0 ]; then
  fail "仓库中存在商业或二进制模板文件："
  printf "         %s\n" "${FORBIDDEN_TEMPLATES[@]}"
else
  pass "未内嵌 BinaryTemplates.swift 或第三方二进制文档模板"
fi

# 4. 检查全部 Git 候选文本文件（含 scripts/）中的硬编码用户路径（兼容 ASCII 与中文/Unicode 用户名）
USER_ROOT="/"
USER_ROOT="${USER_ROOT}Users/"
PATH_MATCHES="$(
  USER_ROOT="$USER_ROOT" /usr/bin/perl -CSDA -ne '
    BEGIN { $pfx = $ENV{USER_ROOT}; }
    if (m{\Q$pfx\E(?!x(?:/|\s|["\x27<>`]|$))[^\s/"\x27<>`]+}) {
      printf "%s:%d:%s", $ARGV, $., $_;
    }
    close ARGV if eof;
  ' "${TEXT_FILES[@]}" 2>/dev/null || true
)"
if [ -n "$PATH_MATCHES" ]; then
  fail "命中敏感/禁止项 [硬编码用户绝对路径]："
  printf "%s\n" "$PATH_MATCHES" | head -n 20 | sed 's/^/         /'
else
  pass "未命中 [硬编码用户绝对路径]（已覆盖 scripts/ 与非 ASCII 用户名）"
fi

check_grep_pattern() {
  local label="$1"
  local pattern="$2"
  shift 2
  local matches
  matches="$(grep -rnE "$pattern" "$@" 2>/dev/null || true)"
  if [ -n "$matches" ]; then
    fail "命中敏感/禁止项 [$label]："
    printf "%s\n" "$matches" | head -n 20 | sed 's/^/         /'
  else
    pass "未命中 [$label]"
  fi
}

# 动态拼接关键词避免脚本自匹配，同时保证 scripts/ 目录全部纳入扫描
COMMERCIAL_PAT="Normal\\.dotm|king""soft|wps""office|nutstore-""editors"
SECRET_PAT="BEGIN (RSA |OPENSSH |EC )?""PRIVATE KEY|ghp""_[A-Za-z0-9]{20,}|sk""-[A-Za-z0-9]{20,}|AIza""[0-9A-Za-z_-]{20,}|AKIA""[0-9A-Z]{16}"

check_grep_pattern "商业办公模板标记" "$COMMERCIAL_PAT" "${TEXT_FILES[@]}"
check_grep_pattern "疑似私钥或 Token" "$SECRET_PAT" "${TEXT_FILES[@]}"

# 5. 检查不应入库的产物或数据库文件
if [ "${#STRAY_FILES[@]}" -gt 0 ]; then
  fail "存在不应入库的二进制/截图/数据库文件："
  printf "         %s\n" "${STRAY_FILES[@]}"
else
  pass "无残留截图、压缩包、数据库或 .DS_Store 文件"
fi

# 6. 检查大文件（> 2MB）
if [ "${#LARGE_FILES[@]}" -gt 0 ]; then
  fail "发现超过 2MB 的候选入库文件："
  printf "         %s\n" "${LARGE_FILES[@]}"
else
  pass "候选入库文件中无超过 2MB 的大文件"
fi

if [ "$FAIL" -ne 0 ]; then
  echo ""
  echo "AUDIT FAILED"
  exit 1
fi

echo ""
echo "AUDIT PASSED"
