# Claude Sandbox Notify Bridge - setup
# Run ONCE in PowerShell (normal user, not admin).

$DIR = $PSScriptRoot

# 1. 装 BurntToast —— 带签名校验的三态分支
if (-not (Get-Module -ListAvailable -Name BurntToast)) {
    # 1a. 先确认 PSGallery 来源未被篡改
    $repo = Get-PSRepository -Name PSGallery -ErrorAction Stop
    if ($repo.SourceLocation -notmatch "^https://www\.powershellgallery\.com/") {
        throw "PSGallery 源地址异常: $($repo.SourceLocation)"
    }

    # 1b. Save-Module 到临时目录,单独校验签名
    $vDir = Join-Path $env:TEMP "bt-verify-$([guid]::NewGuid().Guid.Substring(0,8))"
    Write-Host "下载 BurntToast 到 $vDir 进行签名校验..." -ForegroundColor Cyan
    Save-Module -Name BurntToast -Path $vDir -Force

    $psm1 = Get-ChildItem -Path $vDir -Filter "BurntToast.psm1" -Recurse | Select-Object -First 1
    if (-not $psm1) {
        Remove-Item $vDir -Recurse -Force -ErrorAction SilentlyContinue
        throw "Save-Module 后找不到 BurntToast.psm1"
    }
    $sig = Get-AuthenticodeSignature $psm1.FullName

    Write-Host "BurntToast 签名状态: $($sig.Status)" -ForegroundColor Cyan
    if ($sig.SignerCertificate) {
        Write-Host "  签名者: $($sig.SignerCertificate.Subject)"
        Write-Host "  指纹:   $($sig.SignerCertificate.Thumbprint)"
    }

    # 1c. 三态分支
    switch ($sig.Status) {
        "Valid" {
            Write-Host "签名有效,继续安装" -ForegroundColor Green
        }
        "NotSigned" {
            Write-Warning "BurntToast 未携带 Authenticode 签名(PSGallery 目录签名已于下载时校验)"
            $confirm = Read-Host "是否仍然继续? (y/N)"
            if ($confirm -ne "y") {
                Remove-Item $vDir -Recurse -Force -ErrorAction SilentlyContinue
                throw "用户取消安装"
            }
        }
        default {
            # HashMismatch / NotTrusted / UnknownError —— 直接 abort
            Remove-Item $vDir -Recurse -Force -ErrorAction SilentlyContinue
            throw "BurntToast 签名校验失败: $($sig.Status) —— 拒绝安装"
        }
    }

    Install-Module BurntToast -Scope CurrentUser -Force
    Remove-Item $vDir -Recurse -Force -ErrorAction SilentlyContinue
}

# 2. 生成 32-byte token
$bytes = New-Object byte[] 32
[System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
$token = [Convert]::ToBase64String($bytes)
$tokenPath = Join-Path $DIR "token.txt"
$token | Out-File -FilePath $tokenPath -NoNewline -Encoding ASCII

# 3. 收紧 ACL:仅本用户可读写
icacls $tokenPath /inheritance:r /grant:r "$($env:USERNAME):(R,W)" | Out-Null

# 4. 尝试启动 listener 以探测 URL ACL 是否就位
$test = Start-Process powershell -ArgumentList @(
    "-NoProfile","-WindowStyle","Hidden","-ExecutionPolicy","Bypass","-Command",
    "try { `$l = [System.Net.HttpListener]::new(); `$l.Prefixes.Add('http://127.0.0.1:42729/notify/'); `$l.Start(); `$l.Stop(); exit 0 } catch { exit 5 }"
) -Wait -PassThru -WindowStyle Hidden

if ($test.ExitCode -eq 5) {
    Write-Warning "HttpListener 在当前用户下绑 127.0.0.1:42729 需要 URL ACL"
    Write-Host ""
    Write-Host "请打开**管理员** PowerShell 执行以下一次性命令,然后重跑 setup:" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  netsh http add urlacl url=http://127.0.0.1:42729/notify/ user=`"$env:USERNAME`"" -ForegroundColor Yellow
    Write-Host ""
    exit 1
}

# 5. 首次启动 listener(后续由 devcontainer.json initializeCommand 管理)
Start-Process powershell -ArgumentList @(
    "-NoProfile","-WindowStyle","Hidden","-ExecutionPolicy","Bypass",
    "-File","$DIR\listener.ps1"
) -WindowStyle Hidden

Write-Host ""
Write-Host "======== SETUP COMPLETE ========" -ForegroundColor Green
Write-Host "Token (copy to sandbox-settings.json):"
Write-Host ""
Write-Host "  $token" -ForegroundColor Yellow
Write-Host ""
Write-Host "Listener 已首次启动,后续由 devcontainer.json 的 initializeCommand 自动拉起"
Write-Host "Listener URL: http://127.0.0.1:42729/notify/ (loopback only)"
Write-Host "Log: $DIR\listener.log"
Write-Host ""
Write-Host "下一步:在 devcontainer.json 里加 initializeCommand(见 §4.3)" -ForegroundColor Cyan
