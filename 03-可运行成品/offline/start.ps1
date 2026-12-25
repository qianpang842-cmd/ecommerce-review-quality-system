# Windows PowerShell 5.1: save as UTF-8 with BOM.
param([switch]$NoBrowser)
$ErrorActionPreference='Stop'
$here=$PSScriptRoot
Set-Location -LiteralPath $here
$logs=Join-Path $here 'logs'
New-Item -ItemType Directory -Force -Path $logs | Out-Null
$log=Join-Path $logs ('startup-'+(Get-Date -Format yyyyMMdd-HHmmss)+'.log')
Start-Transcript -Path $log -Force | Out-Null
$exitCode=0
function Docker([string[]]$Arguments,[switch]$AllowFailure) {
    $saved=$ErrorActionPreference
    $ErrorActionPreference='Continue'
    $output=& $script:docker @Arguments 2>&1
    $code=$LASTEXITCODE
    $ErrorActionPreference=$saved
    $message=($output | ForEach-Object { $_.ToString() }) -join "`n"
    if($code -ne 0 -and !$AllowFailure){throw "Docker 命令失败：docker $($Arguments -join ' ')`n$message"}
    return [pscustomobject]@{Code=$code;Text=$message}
}
function Compose([string[]]$Arguments,[switch]$AllowFailure) {
    Docker -Arguments (@('compose','--project-name','quality-review-submission','--file',(Join-Path $here 'docker-compose.yml'))+$Arguments) -AllowFailure:$AllowFailure
}
try {
    Write-Host '正在检查 Docker、镜像、演示数据和可用端口……' -ForegroundColor Cyan
    $cmd=Get-Command docker.exe -ErrorAction SilentlyContinue
    $candidates=@()
    if($cmd){$candidates+=$cmd.Source}
    $candidates+=@("$env:LOCALAPPDATA\Programs\DockerDesktop\resources\bin\docker.exe","$env:ProgramFiles\Docker\Docker\resources\bin\docker.exe",'D:\Develop\Tools\Docker\resources\bin\docker.exe')
    $script:docker=$candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if(!$script:docker){throw '找不到 docker.exe，请安装并启动 Docker Desktop 后重试。'}
    $engine=Docker -Arguments @('info','--format','{{.ServerVersion}}') -AllowFailure
    if($engine.Code -ne 0){
        $apps=@("$env:LOCALAPPDATA\Programs\DockerDesktop\Docker Desktop.exe","$env:ProgramFiles\Docker\Docker\Docker Desktop.exe",'D:\Develop\Tools\Docker\Docker Desktop.exe')
        $app=$apps | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if(!$app){throw 'Docker 引擎未运行，请先打开 Docker Desktop。'}
        Start-Process -FilePath $app -WindowStyle Hidden
        for($i=0;$i -lt 60;$i++){Start-Sleep -Seconds 3;$engine=Docker -Arguments @('info','--format','{{.ServerVersion}}') -AllowFailure;if($engine.Code -eq 0){break}}
        if($engine.Code -ne 0){throw 'Docker 等待超时，请检查 Docker Desktop 的 WSL2 提示后重试。'}
    }
    Write-Host ('Docker 已就绪：'+$engine.Text.Trim()) -ForegroundColor Green
    $archive=@((Join-Path $here 'qr-images.tar'),(Join-Path (Split-Path $here -Parent) 'qr-images.tar')) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if(!$archive){throw '缺少 qr-images.tar，需放在 offline 或其上一级目录。'}
    $stamp=(Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.Substring(0,12).ToLower()
    $images=@('quality-review-backend:latest','quality-review-algo:latest','quality-review-web:latest','mysql:8.0.40')
    $pinned=@("qr-submission-backend:pkg-$stamp","qr-submission-algo:pkg-$stamp","qr-submission-web:pkg-$stamp","mysql:8.0.40")
    $missing=$false
    foreach($image in $pinned){$test=Docker -Arguments @('image','inspect',$image) -AllowFailure;if($test.Code -ne 0){$missing=$true}}
    if($missing){
        Write-Host '首次导入提交包镜像，请稍候……' -ForegroundColor Cyan
        $loaded=Docker -Arguments @('load','--input',$archive);Write-Host $loaded.Text
        for($i=0;$i -lt 3;$i++){$null=Docker -Arguments @('tag',$images[$i],$pinned[$i])}
        foreach($image in $pinned){$null=Docker -Arguments @('image','inspect',$image)}
    }
    $seed=Join-Path $here 'data\seed'
    $required=@('reviews.csv','analysis.jsonl','indices.jsonl','products.csv','categories.csv','category_dim_avg.csv','category_dim_avg.sql')
    $lost=@($required | Where-Object { !(Test-Path -LiteralPath (Join-Path $seed $_)) })
    if($lost.Count -gt 0){
        $zip=Join-Path $here 'seed.zip';if(!(Test-Path -LiteralPath $zip)){throw ('演示数据缺失：'+($lost -join '、'))}
        Expand-Archive -LiteralPath $zip -DestinationPath $seed -Force
    }
    foreach($file in $required){if(!(Test-Path -LiteralPath (Join-Path $seed $file))){throw "解压后仍缺少数据文件：$file"}}
    $bound=Compose -Arguments @('port','web','80') -AllowFailure
    $port=$null
    if($bound.Code -eq 0 -and $bound.Text.Trim() -match ':(\d+)\s*$'){$port=[int]$matches[1]}
    if(!$port){foreach($candidate in 8080..8090){if(!(Get-NetTCPConnection -LocalPort $candidate -State Listen -ErrorAction SilentlyContinue)){$port=$candidate;break}}}
    if(!$port){throw '8080至8090端口均被占用，请关闭其他占用程序后重试。'}
    $env:WEB_PORT=[string]$port
    $env:QR_BACKEND_IMAGE=$pinned[0];$env:QR_ALGO_IMAGE=$pinned[1];$env:QR_WEB_IMAGE=$pinned[2]
    @("WEB_PORT=$port","QR_BACKEND_IMAGE=$($pinned[0])","QR_ALGO_IMAGE=$($pinned[1])","QR_WEB_IMAGE=$($pinned[2])") | Set-Content -LiteralPath (Join-Path $here '.env') -Encoding ASCII
    $null=Compose -Arguments @('config','--quiet')
    Write-Host "正在启动独立提交包，端口 $port，首次初始化可能需要数分钟……" -ForegroundColor Cyan
    $up=Compose -Arguments @('up','-d');Write-Host $up.Text
    $url="http://127.0.0.1:$port";$ready=$false
    for($i=0;$i -lt 120;$i++){
        try{
            $health=Invoke-RestMethod -Uri "$url/api/v1/health" -TimeoutSec 5
            if($health.data.status -eq 'ok' -and [int]$health.data.database -ge 1000){
                $body=@{username='admin';password='QrDemo2026!';captcha='2026'} | ConvertTo-Json
                $login=Invoke-RestMethod -Uri "$url/api/v1/auth/login" -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 10
                $headers=@{Authorization=('Bearer '+$login.data.token)}
                $overview=Invoke-RestMethod -Uri "$url/api/v1/dashboard/overview?refresh=true" -Headers $headers -TimeoutSec 30
                if([long]$overview.data.stats.reviews -ge 125720){$ready=$true;break}
            }
        }catch{}
        Start-Sleep -Seconds 5
    }
    if(!$ready){throw '服务未在规定时间内完成初始化，请查看本次日志末尾的容器输出。'}
    Write-Host "启动成功：$url" -ForegroundColor Green
    Write-Host '账号 admin；口令 QrDemo2026!；验证码 2026。'
    Write-Host "日志：$log"
    if(!$NoBrowser){Start-Process $url}
}catch{
    $exitCode=1
    Write-Host ('启动失败：'+$_.Exception.Message) -ForegroundColor Red
    if($script:docker){try{$details=Compose -Arguments @('logs','--tail','60') -AllowFailure;Write-Host $details.Text}catch{}}
    Write-Host "详细日志已保存：$log"
}finally{Stop-Transcript | Out-Null}
exit $exitCode
