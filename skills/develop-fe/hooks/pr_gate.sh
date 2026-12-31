#!/usr/bin/env bash
# 첫 push·PR 생성 게이트(adr/0038) — 아직 origin에 없는 브랜치를 내보낼 때 기준 브랜치 이후 비머지 커밋이
# 6개를 넘으면 막는다. 첫 push 전이라 강제 push 없이 재구성할 수 있으므로 차단이 정당하다. 이미 origin에
# 있는 브랜치는 다시 쓸 수 없으니 막지 않는다(0034 — push 뒤 수정은 커밋을 더한다).
# `gh pr create` 직전에는 `.claude/cgamja.json` commands.verify_pr 를 돌려 실패하면 막는다(adr/0041 — 개인 CI 대신).
source "$(dirname "$0")/_lib.sh"
cmd="$(j tool_input.command)"
case "$cmd" in *"gh pr create"*|*"git "*push*) ;; *) exit 0;; esac
# push·pr create가 든 세그먼트 하나만 본다(다른 명령의 인자를 refspec으로 읽지 않게)
seg="$(printf '%s' "$cmd" | tr ';&|' '\n\n\n' | grep -m1 -E '(^|[[:space:]])git( -C [^ ]+)? push([[:space:]]|$)|gh pr create')" || exit 0

# -C·cd 경로는 문자열로만 해석한다 — eval 하면 `$(…)` 같은 명령 치환이 훅 안에서 실행된다(PR#14 CodeRabbit, CWE-78).
resolve() {
  local p="$1"
  p="${p#[\"\']}"; p="${p%[\"\']}"
  case "$p" in "~"|"~/"*) p="$HOME${p#\~}";; esac
  case "$p" in /*) printf '%s' "$p";; *) printf '%s' "$dir/$p";; esac
}
dir="$(j cwd)"
# 명령 앞 `cd <경로> &&|;` — 세션 cwd(메인 폴더)와 다른 워크트리에서 push·PR을 내보낼 때 그 폴더를 본다.
# 세그먼트로 자르면 cd 가 떨어져 나가 메인 폴더에서 verify_pr 을 돌리던 문제(2026-11-24 care-app #464).
cdp="$(printf '%s' "$cmd" | sed -nE 's/^[[:space:]]*cd[[:space:]]+([^ ;&|]+)[[:space:]]*(&&|;).*/\1/p')"
[ -n "$cdp" ] && dir="$(resolve "$cdp")"
c="$(printf '%s' "$seg" | sed -nE 's/.*git -C ([^ ]+) push.*/\1/p')"
[ -n "$c" ] && dir="$(resolve "$c")"
[ -d "$dir" ] || exit 0
# `gh pr create --head <브랜치>` 의 브랜치가 다른 워크트리에 체크아웃돼 있으면 그 워크트리를 본다 — cd 없이
# 메인 폴더에서 불러도 그 브랜치의 트리로 커밋 수·verify_pr 를 잰다.
if grep -q 'gh pr create' <<<"$seg"; then
  hb="$(printf '%s' "$seg" | sed -nE 's/.*--head[ =]([^ ]+).*/\1/p')"; hb="${hb#[\"\']}"; hb="${hb%[\"\']}"
  if [ -n "$hb" ]; then
    wt="$(git -C "$dir" worktree list --porcelain 2>/dev/null | awk -v b="refs/heads/$hb" '/^worktree /{p=substr($0,10)} $0=="branch "b{print p; exit}')"
    [ -n "$wt" ] && [ -d "$wt" ] && dir="$wt"
  fi
fi
g() { git -C "$dir" "$@" 2>/dev/null; }
g rev-parse --verify -q origin/main >/dev/null || exit 0

# 내보낼 (로컬 소스, 원격 브랜치) 쌍 — 현재 HEAD가 아니라 refspec이 가리키는 소스를 센다.
# `git push origin feature` 를 다른 브랜치에서 실행해도 feature 의 커밋을 센다(PR#14 CodeRabbit).
pairs=()
if grep -q 'gh pr create' <<<"$seg"; then
  h="$(printf '%s' "$seg" | sed -nE 's/.*--head[ =]([^ ]+).*/\1/p')"
  pairs+=("${h:-HEAD} ${h:-$(g rev-parse --abbrev-ref HEAD)}")
else
  args="$(printf '%s' "$seg" | sed -E 's/.*[[:space:]]push([[:space:]]|$)//')"
  pos=(); for a in $args; do case "$a" in -*) ;; *) pos+=("$a");; esac; done
  if [ "${#pos[@]}" -le 1 ]; then pairs+=("HEAD $(g rev-parse --abbrev-ref HEAD)")
  else
    for r in "${pos[@]:1}"; do
      r="${r#+}"; src="${r%%:*}"; dst="${r#*:}"
      [ -n "$src" ] || continue                       # `:branch` 는 원격 삭제
      pairs+=("$src ${dst#refs/heads/}")
    done
  fi
fi

limit="${CGAMJA_PR_COMMIT_LIMIT:-6}"
pr_base="$(printf '%s' "$seg" | sed -nE 's/.*gh pr create.*--base[ =]([^ ]+).*/\1/p')"
for p in "${pairs[@]}"; do
  src="${p%% *}"; dst="${p#* }"
  [ -n "$dst" ] && [ "$dst" != "HEAD" ] || continue
  g rev-parse --verify -q "origin/$dst" >/dev/null && continue   # 이미 나간 브랜치 — 다시 쓰지 않는다
  tip="$(g rev-parse --verify -q "$src^{commit}")" || continue
  # 기준 = tip의 조상인 origin 브랜치 중 가장 가까운 것 — 스택 PR(아래 PR 브랜치 위에 쌓은 PR)은 아래 PR의
  # 커밋까지 세면 안 된다. `gh pr create --base X`가 있으면 그걸 쓴다.
  if [ -n "$pr_base" ] && g rev-parse --verify -q "origin/$pr_base" >/dev/null; then base="origin/$pr_base"
  else
    base="origin/main"; best="$(g rev-list --count --no-merges "origin/main..$tip")"
    for r in $(g for-each-ref --format='%(refname:short)' refs/remotes/origin); do
      case "$r" in origin/HEAD|origin|"origin/$dst") continue;; esac
      g merge-base --is-ancestor "$r" "$tip" || continue
      n="$(g rev-list --count --no-merges "$r..$tip")"
      [ "${n:-999}" -lt "${best:-999}" ] && { best="$n"; base="$r"; }
    done
  fi
  n="$(g rev-list --count --no-merges "$base..$tip")"; n="${n:-0}"
  [ "$n" -le "$limit" ] && continue
  script="$(cd "$(dirname "$0")/../scripts" && pwd)/restack.sh"
  deny "[commits] 첫 push 전 커밋 ${n}개(${dst}, 기준 ${base}) — PR당 ${limit}개 이하(adr/0038). 지금이 강제 push 없이 접을 수 있는 마지막 시점이다.
  bash $script -C $dir --base ${base#origin/} [--type fix] <scope> \"<feat 요약>\" [\"<test 요약>\"] [\"<design 요약>\"] [\"<openspec 요약>\"]
test · chore(design) · feat|fix · docs(openspec) 최대 4개로 경로 재구성한다(트리 불변 확인·되돌리는 명령 출력). 커밋 본문은 BODY_TEST/BODY_FEAT, 트레일러는 TRAILER 환경변수. 그다음 다시 push."
done

# PR 직전 검사(adr/0041) — 선언이 없거나 null 이면 지나간다(pre-push 훅이 같은 검사를 하는 레포).
grep -q 'gh pr create' <<<"$seg" || exit 0
vpr="$(python3 -c 'import json,sys;print((json.load(open(sys.argv[1])).get("commands") or {}).get("verify_pr") or "")' "$dir/.claude/cgamja.json" 2>/dev/null)"
[ -n "$vpr" ] || exit 0
# 이미 통과한 커밋이면 다시 돌리지 않는다(scripts/verify_pr.sh)
out="$(bash "$(dirname "$0")/../scripts/verify_pr.sh" "$dir" 2>&1)" && exit 0
deny "[verify_pr] \`$vpr\` 실패 — PR 전에 고친다(adr/0041). 마지막 20줄:
$(printf '%s' "$out" | tail -20)"
