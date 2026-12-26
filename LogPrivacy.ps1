# Presentation only. Never pass the result back to parsers or job control.
function Protect-DownloaderLog([string]$Text) {
    if (!$Text) { return '' }
    # Inspect the complete record, including wrapped headers and escaped JSON.
    # Discard the entire suspect record instead of trying to locate a value's end.
    $scan = [Net.WebUtility]::UrlDecode($Text)
    if ($scan -match '\\u00') {
        $scan = [regex]::Replace($scan, '\\u00([a-fA-F0-9]{2})', {
            param($m) [char][Convert]::ToInt32($m.Groups[1].Value,16)
        })
    }
    $scan = $scan -replace '\\+(?=["''/])','' -replace '[\x00-\x1f]+',' ' -replace '：',':'
    if ($scan -match '(?i)(?:--(?:po[-_]?token|integrity[-_]?token|access[-_]?token|refresh[-_]?token|authorization)\b|[?&](?:policy|key-pair-id)=|\s(?:TRUE|FALSE)\s+\S+\s+(?:TRUE|FALSE)\s+-?\d+\s+\S+\s+|(?:^|[\s:])basic\s+\S+)') {
        return '[已隱藏可能含敏感資訊的紀錄]'
    }
    if ($scan -match '(?i)(?:\b(?:SAPISID|APISID|SIDCC|__Host-\w+|X-Goog-AuthUser|X-Goog-Visitor-Id|X-YouTube-Identity-Token|sessionIndex|dataSyncId|delegatedSessionId|refreshToken|accessToken|client_secret|id_token|secret|csrf|xsrf|credentials?)["''\s]*[:=]|["'']name["'']\s*:\s*["''](?:SID|SAPISID|LOGIN_INFO|__Secure-)|["'']value["'']\s*:.*["'']domain["'']\s*:|["'']domain["'']\s*:.*["'']value["'']\s*:|--(?:add-header|http-headers|password|username)\b|(?:po[ _.-]?token|integrity[ _.-]?token)\s+[a-z0-9._-]{16,}|(?:\?|&)(?:sig|lsig|signature|expire|expires|x-goog-signature|x-amz-signature)=)') {
        return '[已隱藏可能含敏感資訊的紀錄]'
    }
    if ($scan -match '(?i)(?:\b(?:authorization|proxy-authorization|set-cookie|cookie[s]?|bearer|basic|sapisidhash|oauth)\s*[:=]|(?:bearer|sapisidhash)\s+\S+|--(?:cookies(?:-from-browser)?|add-headers?|username|password|netrc|extractor-args|proxy|video-password)\b|command.line config|googlevideo\.com|/videoplayback\b)' -or
        $scan -match '(?i)(?:^|[^\w])(?:__Secure-[\w-]+|(?:HS|SAP|AP|S)?SID(?:CC)?|LOGIN_INFO|VISITOR_INFO1_LIVE|(?:po|integrity|access|refresh|id|auth|csrf|session|visitor|identity)?[ _.-]*token|pot|auth|password|passwd|signature|sig|lsig|session(?:[ _-]?id)?|visitor[ _-]?data|api[ _-]?key|account(?:[ _-]?(?:name|id|email))?|email|user(?:name|[ _-]?id)?|cookies?|authorization)["''\s]*(?:[:=]|\bis\s)' -or
        $scan -match '(?i)(?:https?://\S*(?:[?&](?:expire|expires|key|s|n|x-goog-[\w-]+|x-amz-[\w-]+)=|@)|[\w.+-]+@[\w.-]+\.[a-z]{2,}|logged in as\s|signed in as\s)' -or
        $Text -match '(?i)\t(?:TRUE|FALSE)\t[^\t]*\t(?:TRUE|FALSE)\t\d+\t|(?m)^\s*(?:at \S+.*(?:\(|:line )|Traceback \()') {
        return '[已隱藏可能含敏感資訊的紀錄]'
    }
    return ($Text -replace '[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]','').TrimEnd()
}

# Raw output can contain arbitrary metadata and unlabelled continuation lines.
# Project only recognised diagnostics; never forward the original payload.
function Get-DownloadLogMessage([string]$Line) {
    if ($Line -match '^WARNING:') {
        if ($Line -match 'Unable to download (?:video )?thumbnail|Failed to (?:download|fetch) (?:the )?thumbnail') {
            return '警告：無法取得封面，輸出檔可能沒有封面。'
        }
        if ($Line -match 'Skipping (?:player )?client .+ since it does not support|unsupported player client') {
            return '警告：部分來源用戶端不相容，已略過。'
        }
        if ($Line -match 'formats?.*(?:missing (?:a |the )?url|missing required (?:fields|information))') {
            return '警告：部分格式缺少必要資訊，請核對實際選用的來源格式。'
        }
        if ($Line -match 'some formats may be missing|some .{0,80}formats have been skipped|formats? (?:are|is) unavailable') {
            return '警告：部分來源格式可能無法取得，請核對實際選用的來源格式。'
        }
        if ($Line -match 'missing optional metadata|optional metadata .{0,60}(?:missing|not available)') {
            return '警告：缺少非必要的音訊標籤，請核對輸出檔資訊。'
        }
        if ($Line -match 'timed out|connection reset|HTTP Error (?:429|5\d\d)' -and $Line -match '\bRetrying\b') {
            return '警告：網路要求失敗，正在重試。請以最後的下載結果為準。'
        }
    }
    if ($Line -match '^(?:WARNING|ERROR):') {
        if ($Line -match 'No space left on device|disk full|WinError 112|Errno 28\b') { return '磁碟空間不足，請清出空間或更換輸出資料夾。' }
        if ($Line -match 'Permission denied|access is denied|WinError 5\b|Errno 13\b') { return '存取遭拒，請檢查檔案權限與輸出資料夾。' }
        if ($Line -match 'YAD destination already exists') { return '來源、目標、封面或暫存檔已存在，未覆寫。請檢查輸出資料夾或改用空資料夾。' }
        if ($Line -match 'Requested format is not available|unsupported (?:audio )?format') { return '沒有符合要求的可用格式，請檢查來源音訊與容器。' }
        if ($Line -match 'unsupported URL') { return '不支援此網址，請確認影片或播放清單連結。' }
        if ($Line -match 'timed out|connection (?:reset|refused)|network is unreachable|name resolution') { return '連線失敗或逾時，請檢查網路後重試。' }
        if ($Line -match '\b(FFmpeg|FFprobe|yt-dlp) exited with (?:exit )?code (-?\d{1,10})\b') { return "$($Matches[1]) 結束代碼 $($Matches[2])，請檢查依賴版本與輸出位置。" }
    }
    if ($Line -match '^(?:WARNING|ERROR):.*provided YouTube account cookies are no longer valid') {
        return 'yt-dlp 回報帳號 Cookie 已失效，請重新登入後再試。'
    }
    if ($Line -match '^(?:WARNING|ERROR):.*(?:being used by another process|WinError 32|sharing violation)') {
        return '檔案正由其他程序使用，請關閉占用檔案的程式再試。'
    }
    if ($Line -match '^ERROR:\s*Postprocessing:') { return '音訊後處理發生錯誤，請檢查輸出位置、可用空間與 FFmpeg。' }
    if ($Line -match '^(?:ERROR|WARNING):.*(?:HTTP Error |HTTP status )(\d{3})\b') { return "網路要求回傳 HTTP $($Matches[1])，請檢查連線與存取權限。" }
    if ($Line -match '^ERROR:.*(?:unavailable|private video|sign in)') { return '無法存取影片，請檢查影片可用性與登入權限。' }
    if ($Line -match '^ERROR:') { return 'yt-dlp 回報錯誤，請檢查網址、網路與輸出權限。' }
    if ($Line -match '^WARNING:') { return '警告：無法辨識 yt-dlp 警告原因。請核對輸出檔及下載摘要。' }
    if ($Line -match '^\[download\] Downloading item (\d+) of (\d+)') { return "播放清單第 $($Matches[1])／$($Matches[2]) 項" }
    if ($Line -match '^\[download\].*Skipping fragment') { return '部分片段已略過，請核對輸出。' }
    if ($Line -match '^\[download\].+ has already been (?:downloaded|recorded in the archive)\s*$') { return '已有下載或封存紀錄，略過本項。' }
    if ($Line -match '^\[download\]\s+(\d{1,3})(?:\.\d+)?%') {
        $percent = [int]$Matches[1]
        if ($percent -gt 100) { return }
        $bucket = [math]::Floor($percent / 10)
        if ($null -ne $Script:LogProgressBucket -and $bucket -le $Script:LogProgressBucket) { return }
        $Script:LogProgressBucket = $bucket
        return "本項傳輸 $percent%"
    }
}
