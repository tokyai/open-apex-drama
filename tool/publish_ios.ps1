# 作者 SHIXIAOYANG，2026/12/14。双击选择并确认，拖入签名 IPA 直接发布，-DryRun 仅做本地预检。
param(
    [string]$Ipa,
    [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
# 双击快捷方式时没有文件参数，按需加载 Windows 自带的文件选择框。
$pickFile = [string]::IsNullOrWhiteSpace($Ipa)
if ($pickFile) {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    try {
        $dialog.Title = '选择已签名的 ApexDrama 安装包'
        $dialog.Filter = 'iOS 安装包 (*.ipa)|*.ipa'
        $dialog.RestoreDirectory = $true
        if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
            Write-Host '已取消选择，未上传。'
            exit 0
        }
        $Ipa = $dialog.FileName
    } finally {
        $dialog.Dispose()
    }
}

# 通过参数数组保留路径中的空格和中文；不读取、上传任何私钥。
$package = Get-Item -LiteralPath $Ipa
if ($package.Extension -ne '.ipa' -or $package.PSIsContainer) {
    throw '请选择或拖入已签名的 .ipa 文件。'
}
# 选择文件不等于授权上传，默认聚焦“否”。拖拽和带路径的命令行保留原流程。
if ($pickFile -and -not $DryRun) {
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "确认校验并发布以下安装包？`n`n$($package.FullName)`n`n校验通过后将上传到更新服务器。",
        'ApexDrama · 确认发布',
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question,
        [System.Windows.Forms.MessageBoxDefaultButton]::Button2
    )
    if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) {
        Write-Host '已取消发布，未上传。'
        exit 0
    }
}

$arguments = @('-X', 'utf8', (Join-Path $PSScriptRoot 'publish_mobile.py'), '--ios', $package.FullName)
if (-not $DryRun) {
    # 本机自用配置留在仓库外。明确设置的部署环境始终优先，避免混用目标。
    $localConfig = Join-Path $env:LOCALAPPDATA 'ApexDrama\publish\ios.json'
    if (-not $env:APEX_SSH_HOST -and -not $env:APEX_APP_ROOT -and (Test-Path -LiteralPath $localConfig)) {
        $settings = Get-Content -LiteralPath $localConfig -Encoding UTF8 -Raw | ConvertFrom-Json
        $env:APEX_SSH_HOST = $settings.host
        $env:APEX_APP_ROOT = $settings.root
        $env:APEX_SSH_CONFIG = Join-Path (Split-Path -Parent $localConfig) 'ssh_config'
    }
    $arguments += '--publish'
}
& python @arguments
exit $LASTEXITCODE
