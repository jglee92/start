# =====================================================================
#  Local content self-heal - run by Windows Task Scheduler several times
#  each morning. Supersedes sync_content.bat: it (1) pulls remote content,
#  (2) restores locally-missing tracked files, and crucially (3) FORCE-
#  TRIGGERS the GitHub content workflow if today's content is still missing.
#
#  Why: GitHub Actions schedule(cron) events get dropped en masse on high-
#  load days (happened 2026-08-07/27/28 - primary + cron backstops all
#  missed together). Adding more GitHub cron backstops is useless - they
#  drop together. Instead the reliable LOCAL scheduler force-generates via
#  workflow_dispatch, which (unlike schedule events) is not dropped by load.
#
#  Triggers at most once per day (marker file) so on non-content days
#  (market holidays) it doesn't re-trigger every slot - that day's workflow
#  no-ops via daily_content.py's own logic. Sunday is skipped outright.
#  ASCII-only on purpose: PowerShell 5.1 reads .ps1 as cp949, so Korean
#  text here would be mangled into parse errors.
#  Log: content_sync.log
# =====================================================================
$ErrorActionPreference = 'SilentlyContinue'
# Build path from $env:USERPROFILE at runtime so the Korean username never
# appears as literal text in this .ps1 (PS 5.1 reads .ps1 as cp949; literal
# Korean here would be mangled and break Set-Location/paths silently).
$proj = Join-Path $env:USERPROFILE 'Desktop\STOCK_PROJECT\kr_screener'
Set-Location $proj
$log = Join-Path $proj 'content_sync.log'
function Log($m) { Add-Content -Path $log -Value ("[{0}] {1}" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $m) -Encoding utf8 }

Log 'ensure_content: pull start'
git pull *>> $log

# us_screener(미국) 레포도 아침에 로컬로 당겨온다 — 한국어 미국 브리핑(kr_briefing.txt)·
# 카드가 그 레포 content_out에 쌓이므로, 네이버에 붙일 수 있게 로컬로 내려받는다.
#
# 2026-12-07: 이 pull이 실패해도 아무 로그도 안 남아(종료 코드 체크가 없었음),
# 깃 자격증명이 며칠간 조용히 실패하는 바람에 원격은 12/6까지 정상 생성됐는데
# 로컬만 12/2에 멈춰 선 채 5일을 방치됨(사용자 신고로 발견). 실패 시 최소한
# 로그에는 남도록 종료 코드 체크 추가.
$us = Join-Path $env:USERPROFILE 'Desktop\STOCK_PROJECT\us_screener'
if (Test-Path $us) {
    Log 'ensure_content: us_screener pull'
    git -C $us pull *>> $log
    if ($LASTEXITCODE -ne 0) {
        Log "ensure_content: WARNING us_screener pull FAILED (exit $LASTEXITCODE) - local copy may be stale"
    }
}

# Integrity: a clean pull once left tracked files locally missing
# (2026-07-27, antivirus/indexer lock suspected). If content_out shows
# deletions (' D '), restore them.
$missing = (git status --porcelain content_out) | Where-Object { $_ -match '^ D ' }
if ($missing) {
    Log 'ensure_content: WARNING local files missing after pull - restoring'
    git checkout -- content_out *>> $log
}

# Check today's content (machine TZ = KST). If absent, force-trigger workflow.
$today = (Get-Date).ToString('yyyy-MM-dd')
$draft = Join-Path $proj "content_out\$today\blog_draft.txt"
$marker = Join-Path $env:LOCALAPPDATA "moneycheckup_content_triggered_$today.flag"

# 2026-11-12: a one-shot marker (triggered once -> never retried) left today
# stranded when the triggered workflow_dispatch run itself ended in
# startup_failure (a one-off GitHub runner provisioning glitch - rerunning the
# identical workflow immediately succeeded, so this was not a code bug). Same
# gap as econ-briefing.yml hit the same morning. Now retries up to 3 times,
# >=20min apart, tracked as "count|last-attempt-time" in the marker file.
if ((Get-Date).DayOfWeek -eq 'Sunday') {
    Log "ensure_content: Sunday - no content day, skip"
}
elseif (Test-Path $draft) {
    Log "ensure_content: today ($today) content present - OK"
}
else {
    $attempts = 0
    $lastTry = [datetime]::MinValue
    if (Test-Path $marker) {
        $raw = (Get-Content $marker -Raw -ErrorAction SilentlyContinue)
        if ($raw -match '^(\d+)\|(.+)$') {
            $attempts = [int]$Matches[1]
            try { $lastTry = [datetime]::Parse($Matches[2]) } catch {}
        }
    }
    $minsSince = (New-TimeSpan -Start $lastTry -End (Get-Date)).TotalMinutes
    if ($attempts -lt 3 -and $minsSince -ge 20) {
        Log "ensure_content: today ($today) content missing (attempt $($attempts + 1)/3) - force-triggering daily-content.yml"
        & 'C:\Program Files\GitHub CLI\gh.exe' workflow run daily-content.yml *>> $log
        if ($?) { "$($attempts + 1)|$((Get-Date).ToString('o'))" | Set-Content -Path $marker -Encoding utf8; Log 'ensure_content: trigger OK, marker updated' }
        else { Log 'ensure_content: trigger FAILED (gh) - will retry next slot' }
    }
    else {
        Log "ensure_content: today ($today) content still missing after $attempts attempt(s) - waiting"
    }
}

# AI 배경 카드(ai-cards.yml)도 스케줄 드롭 대비 로컬에서 보장 — 오늘 후보 폴더가
# 없으면 워크플로우를 강제 트리거. content와 별개 마커 사용. econ/content와 같은
# 이유(트리거한 run 자체가 startup_failure로 끝나도 재시도되게)로 attempt-count 패턴.
$cards = Join-Path $proj "content_out\$today\ai_card_candidates\cover.png"
$cmark = Join-Path $env:LOCALAPPDATA "moneycheckup_cards_triggered_$today.flag"
if ((Get-Date).DayOfWeek -eq 'Sunday') {
    # 일요일은 카드도 스킵
}
elseif (Test-Path $cards) {
    Log "ensure_content: today ($today) AI cards present - OK"
}
else {
    $cAttempts = 0
    $cLastTry = [datetime]::MinValue
    if (Test-Path $cmark) {
        $craw = (Get-Content $cmark -Raw -ErrorAction SilentlyContinue)
        if ($craw -match '^(\d+)\|(.+)$') {
            $cAttempts = [int]$Matches[1]
            try { $cLastTry = [datetime]::Parse($Matches[2]) } catch {}
        }
    }
    $cMinsSince = (New-TimeSpan -Start $cLastTry -End (Get-Date)).TotalMinutes
    if ($cAttempts -lt 3 -and $cMinsSince -ge 20) {
        Log "ensure_content: today ($today) AI cards missing (attempt $($cAttempts + 1)/3) - force-triggering ai-cards.yml"
        & 'C:\Program Files\GitHub CLI\gh.exe' workflow run ai-cards.yml *>> $log
        if ($?) { "$($cAttempts + 1)|$((Get-Date).ToString('o'))" | Set-Content -Path $cmark -Encoding utf8 }
    }
    else {
        Log "ensure_content: today ($today) AI cards still missing after $cAttempts attempt(s) - waiting"
    }
}

# 경제뉴스 정리(econ-briefing.yml)도 같은 이유로 로컬 보장 - 2026-09-04 06:00 KST
# 정규 슬롯이 통째로 드롭되고 07:30 GitHub 백스톱마저 25분 밀려 07:55에야 만들어진
# 사고 이후 추가. workflow_dispatch는 클라우드 cron 큐잉 지연이 없어 백스톱보다
# 빠르게 복구된다. generate_econ_briefing.py가 멱등이라 반복 트리거해도 안전.
#
# 2026-11-12: 마커가 "트리거 성공 여부"만 기록하고 "실제 생성 성공 여부"는 확인 안 해서,
# 트리거한 workflow_dispatch 실행 자체가 startup_failure(GitHub 러너 기동 실패 - 일회성
# 인프라 문제, 동일 파일로 즉시 재실행하니 바로 성공해 코드 문제는 아니었음)로 끝나면
# 그날 더 이상 아무도 재시도를 안 해 사용자 신고 전까지 방치됐음. 그날 GH 쪽 정규 슬롯
# +07:30 백스톱까지 같이 드롭된 날과 겹쳐 로컬 쪽 유일한 시도가 실패하자 안전망이 전혀
# 없었음. 마커에 "횟수|마지막 시도 시각"을 남겨 최대 3회까지, 20분 이상 간격으로 재시도.
$econ = Join-Path $proj "content_out\$today\econ\econ_briefing.txt"
$emark = Join-Path $env:LOCALAPPDATA "moneycheckup_econ_triggered_$today.flag"
if ((Get-Date).DayOfWeek -eq 'Sunday') {
    # 일요일은 econ도 스킵
}
elseif (Test-Path $econ) {
    Log "ensure_content: today ($today) econ briefing present - OK"
}
else {
    $attempts = 0
    $lastTry = [datetime]::MinValue
    if (Test-Path $emark) {
        $raw = (Get-Content $emark -Raw -ErrorAction SilentlyContinue)
        if ($raw -match '^(\d+)\|(.+)$') {
            $attempts = [int]$Matches[1]
            try { $lastTry = [datetime]::Parse($Matches[2]) } catch {}
        }
    }
    $minsSince = (New-TimeSpan -Start $lastTry -End (Get-Date)).TotalMinutes
    if ($attempts -lt 3 -and $minsSince -ge 20) {
        Log "ensure_content: today ($today) econ briefing missing (attempt $($attempts + 1)/3) - force-triggering econ-briefing.yml"
        & 'C:\Program Files\GitHub CLI\gh.exe' workflow run econ-briefing.yml *>> $log
        if ($?) {
            "$($attempts + 1)|$((Get-Date).ToString('o'))" | Set-Content -Path $emark -Encoding utf8
        }
    }
    else {
        Log "ensure_content: today ($today) econ briefing still missing after $attempts attempt(s) - waiting"
    }
}

# 에버그린 블로그(blog-article.yml)도 같은 이유로 로컬 보장 - 2026-11-02~03 이틀
# 연속 스케줄 자체가 통째로 드롭됐는데 이 워크플로우는 로컬 self-heal도 GitHub
# 측 백스톱도 없어 아무도 못 알아챈 사고 이후 추가(사용자 신고로 발견). 3일
# 간격 발행이라 '오늘 새 글 없음'이 정상인 날이 더 많으므로(파일 존재로 판단
# 불가) 그냥 하루 1회 무조건 트리거 - publish_blog_article.py가 발행 간격을
# 자체 게이트하므로 매일 트리거해도 안전(평소엔 몇 초짜리 no-op). 시의성 없는
# 콘텐츠라 주말에도 발행하므로 일요일 스킵 없음.
$blogMark = Join-Path $env:LOCALAPPDATA "moneycheckup_blogarticle_triggered_$today.flag"
if (-not (Test-Path $blogMark)) {
    Log "ensure_content: blog-article.yml daily force-trigger"
    & 'C:\Program Files\GitHub CLI\gh.exe' workflow run blog-article.yml *>> $log
    if ($?) { New-Item -ItemType File -Path $blogMark -Force | Out-Null }
}

# ============ us_screener (US market) morning pipeline force-trigger ============
# GitHub schedule events run 2-8h late on us_screener too (prices "06:00" often
# actually starts 08-14h; fundamentals takes ~33min). workflow_dispatch is not
# dropped, so we force the chain locally to land the US briefing before 07:30 KST:
#   1) prices + fundamentals first,
#   2) after >=40min (fundamentals ~33min) the KR-format briefing, so its
#      going-concern list uses same-day audit data.
# Only KST Tue-Sat (mornings after a US regular session; Sun/Mon = US closed).
# Gated to >=06:00 KST (=21:00 UTC) so prices run after the US close under both
# EST and EDT. The top-of-script 'git -C $us pull' then downloads the result on a
# later slot. Two independent once-per-day markers stage the two steps.
$usDow = (Get-Date).DayOfWeek
if ($usDow -ne 'Sunday' -and $usDow -ne 'Monday' -and (Get-Date).Hour -ge 6) {
    $ghExe = 'C:\Program Files\GitHub CLI\gh.exe'
    $usToday = (Get-Date).ToString('yyyy-MM-dd')
    $usDataMark = Join-Path $env:LOCALAPPDATA "mn_scan_data_triggered_$usToday.flag"
    $usInsMark = Join-Path $env:LOCALAPPDATA "mn_scan_insight_triggered_$usToday.flag"
    if (-not (Test-Path $usDataMark)) {
        Log 'ensure_content: US prices+fundamentals force-trigger'
        & $ghExe workflow run daily-prices.yml -R jglee92/MN_SCAN *>> $log
        & $ghExe workflow run daily-fundamentals.yml -R jglee92/MN_SCAN *>> $log
        New-Item -ItemType File -Path $usDataMark -Force | Out-Null
    }
    elseif (-not (Test-Path $usInsMark)) {
        $usAge = (New-TimeSpan -Start (Get-Item $usDataMark).LastWriteTime -End (Get-Date)).TotalMinutes
        if ($usAge -ge 40) {
            Log ('ensure_content: US briefing force-trigger (data +{0}min)' -f [int]$usAge)
            & $ghExe workflow run daily-insight.yml -R jglee92/MN_SCAN *>> $log
            New-Item -ItemType File -Path $usInsMark -Force | Out-Null
        }
        else {
            Log ('ensure_content: US briefing waiting (data +{0}min, need 40)' -f [int]$usAge)
        }
    }
    else {
        Log 'ensure_content: US pipeline already triggered today - OK'
    }
}
Log 'ensure_content: done'
