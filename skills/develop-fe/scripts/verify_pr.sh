#!/usr/bin/env bash
# PR 직전 검사(commands.verify_pr)를 커밋마다 한 번만 돌린다. 쓰임: verify_pr.sh [워크트리]
# 통과한 커밋과 명령을 그 워크트리의 git 폴더에 적어 두고, 같은 커밋이고 고친 파일이 없으면 다시 돌리지 않는다.
# pr_gate.sh도 이것을 부른다. 직접 먼저 돌렸다면 PR을 만들 때 되풀이하지 않는다(2026-12-31, 같은 커밋을 두 번 검사해 PR이 막힌 일).
dir="$(cd "${1:-.}" 2>/dev/null && pwd)" || exit 1
vpr="$(python3 -c 'import json,sys;print((json.load(open(sys.argv[1])).get("commands") or {}).get("verify_pr") or "")' "$dir/.claude/cgamja.json" 2>/dev/null)"
[ -n "$vpr" ] || exit 0
# 고친 파일이 있거나 git이 실패하면 빈 값 — 기록하지도 건너뛰지도 않는다.
state() {
  local head dirty
  head="$(git -C "$dir" rev-parse --verify -q HEAD)" || return 0
  dirty="$(git -C "$dir" status --porcelain 2>/dev/null)" || return 0
  [ -z "$dirty" ] && printf '%s %s' "$head" "$vpr"
}
stamp="$(git -C "$dir" rev-parse --absolute-git-dir 2>/dev/null)/cgamja-verify-pr"
before="$(state)"
if [ -n "$before" ] && [ "$(cat "$stamp" 2>/dev/null)" = "$before" ]; then
  echo "[verify_pr] 이미 통과한 커밋이라 건너뜀"
  exit 0
fi
(cd "$dir" && bash -c "$vpr") || exit $?
[ -n "$before" ] && [ "$(state)" = "$before" ] && printf '%s' "$before" > "$stamp" 2>/dev/null
exit 0
