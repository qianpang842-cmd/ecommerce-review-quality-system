<#
  一键启动：加载镜像 → 检查数据 → 起容器 → 等健康 → 打开浏览器
  用法：右键「使用 PowerShell 运行」，或在 PowerShell 里执行
        powershell -ExecutionPolicy Bypass -File .\一键启动.ps1
#>
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $here

function Info($m) { Write-Host "[ 准备 ] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[ 完成 ] $m" -ForegroundColor Green }
function Bad($m)  { Write-Host "[ 失败 ] $m" -ForegroundColor Red }

# ── 1. Docker 引擎 ───────────────────────────────────────────────
$docker = 'D:\Develop\Tools\Docker\resources\bin\docker.exe'
if (-not (Test-Path $docker)) { $docker = 'docker' }
try { & $docker version --format '{{.Server.Version}}' 2>$null | Out-Null } catch { }
$srv = (& $docker version --format '{{.Server.Version}}' 2>$null)
if (-not $srv) {
    Info 'Docker 引擎未运行，正在启动 Docker Desktop（约需 1–2 分钟）……'
    $cands = @(
        'D:\Develop\Tools\Docker\Docker Desktop.exe',
        "$env:ProgramFiles\Docker\Docker\Docker Desktop.exe",
        'C:\Program Files\Docker\Docker\Docker Desktop.exe'
    )
    $exe = $cands | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    if ($exe) { Start-Process $exe } else { Bad '找不到 Docker Desktop，请先安装 Docker Desktop 4.30 以上版本'; exit 1 }
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Seconds 3
        $srv = (& $docker version --format '{{.Server.Version}}' 2>$null)
        if ($srv) { break }
        Write-Host '.' -NoNewline
    }
    if (-not $srv) { Bad '等待超时，请手动打开 Docker Desktop，等鲸鱼图标稳定后重跑本脚本'; exit 1 }
}
Ok "Docker 引擎就绪（$srv）"

# ── 2. 镜像 ──────────────────────────────────────────────────────
$need = @('quality-review-backend:latest', 'quality-review-algo:latest', 'quality-review-web:latest', 'mysql:8.0.40')
$missing = @()
foreach ($img in $need) {
    & $docker image inspect $img 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { $missing += $img }
}
if ($missing.Count -gt 0) {
    Info "缺少 $($missing.Count) 个镜像，开始从 qr-images.tar 导入（约 680 MB，需要 3–5 分钟）……"
    if (-not (Test-Path (Join-Path $here 'qr-images.tar'))) { Bad '找不到 qr-images.tar，请确认它与本脚本在同一目录'; exit 1 }
    & $docker load -i (Join-Path $here 'qr-images.tar')
    if ($LASTEXITCODE -ne 0) { Bad '镜像导入失败，可能是 Docker 版本过旧（需 20.10 以上）'; exit 1 }
    Ok '镜像导入完成'
} else {
    Ok '镜像已存在，跳过导入'
}

# ── 3. 数据 ──────────────────────────────────────────────────────
$needFiles = @('reviews.csv', 'analysis.jsonl', 'indices.jsonl', 'products.csv', 'categories.csv', 'category_dim_avg.csv')
$seed = Join-Path $here 'data\seed'
$lost = @()
foreach ($f in $needFiles) { if (-not (Test-Path (Join-Path $seed $f))) { $lost += $f } }
if ($lost.Count -gt 0) {
    if (Test-Path (Join-Path $here 'seed.zip')) {
        Info '数据文件不全，正在从 seed.zip 解压……'
        Expand-Archive -Path (Join-Path $here 'seed.zip') -DestinationPath $seed -Force
    } else {
        Bad "数据文件缺失：$($lost -join '、')，且找不到 seed.zip"; exit 1
    }
}
$rows = (Get-Content (Join-Path $seed 'reviews.csv') -TotalCount 2).Count
Ok "演示数据就绪（reviews.csv 存在，$((Get-Item (Join-Path $seed 'reviews.csv')).Length / 1MB -as [int]) MB）"

# ── 4. 端口 ──────────────────────────────────────────────────────
$port = $null
foreach ($p in 8080..8090) {
    if (-not (Get-NetTCPConnection -LocalPort $p -State Listen -ErrorAction SilentlyContinue)) { $port = $p; break }
}
if (-not $port) { Bad '8080–8090 端口都被占用，请先关掉占用端口的程序'; exit 1 }
$env:WEB_PORT = "$port"
Ok "使用端口 $port"

# ── 5. 起容器 ────────────────────────────────────────────────────
Info '正在启动四个容器（首次启动要建库并导入 12.5 万条评论，约需 3–5 分钟）……'
& $docker compose up -d
if ($LASTEXITCODE -ne 0) { Bad '容器启动失败，执行 docker compose logs 查看原因'; exit 1 }

# ── 6. 等就绪 ────────────────────────────────────────────────────
$url = "http://localhost:$port"
$ready = $false
$seen = 0
for ($i = 0; $i -lt 120; $i++) {
    Start-Sleep -Seconds 5
    try {
        $r = Invoke-WebRequest -Uri "$url/api/v1/health" -UseBasicParsing -TimeoutSec 5
        if ($r.StatusCode -eq 200) {
            $j = $r.Content | ConvertFrom-Json
            $seen = [int]$j.data.database
            if ($j.data.status -eq 'ok' -and $seen -ge 1000) { $ready = $true; break }
            Write-Host ("已导入 {0} 个商品…" -f $seen) -NoNewline
        }
    } catch { }
    Write-Host '.' -NoNewline
}
Write-Host ''
if ($ready) {
    Ok "数据导入完成（$seen 个商品），系统就绪：$url"
} else {
    Write-Host "[ 提示 ] 服务在运行，但数据还在导入（当前 $seen 个商品），再等几分钟刷新浏览器即可" -ForegroundColor Yellow
}

Start-Process $url
Write-Host ''
Write-Host '──────────────────────────────────────────────' -ForegroundColor DarkGray
Write-Host "  访问地址：$url"
Write-Host '  账号：admin    口令：QrDemo2026!    验证码：2026'
Write-Host '  停止：docker compose stop     删除：docker compose down'
Write-Host '──────────────────────────────────────────────' -ForegroundColor DarkGray
