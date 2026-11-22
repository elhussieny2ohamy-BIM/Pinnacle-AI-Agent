# =============================================================================
# Pinnacle AI Agent - All-in-One offline installer
# -----------------------------------------------------------------------------
# Runs from the self-extracting payload inside
#   %LOCALAPPDATA%\PINNACLE\AllInOne
# and performs no network access. Every runtime, server, wheel and add-in it
# needs is already under .\payload.
# =============================================================================
[CmdletBinding()]
param(
    [switch] $SkipVerify,
    [switch] $NoShortcuts,
    [switch] $Force
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$Root = $PSScriptRoot
$Payload = Join-Path $Root 'payload'
$LogPath = Join-Path $env:TEMP 'pinnacle-ai-agent-install.log'
$script:Transcript = $false
$script:StepResults = [ordered]@{}
function Record-Step([string] $Name, [string] $Status, [string] $Detail = '') {
    $script:StepResults[$name] = @{ Status = $status; Detail = $detail }
}

try {
    Start-Transcript -Path $LogPath -Append -Force | Out-Null
    $script:Transcript = $true
} catch { }

function Write-Step([string] $Message) {
    Write-Host ""
    Write-Host "== $Message" -ForegroundColor Cyan
}

function Assert-Payload([string] $Path) {
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "The offline payload is incomplete. Missing: $Path"
    }
}

function Copy-Tree([string] $Source, [string] $Destination) {
    if (-not (Test-Path -LiteralPath $Source)) { throw "Source not found: $Source" }
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    $arguments = @($Source, $Destination, '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:2', '/W:2')
    & robocopy @arguments | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE): $Source -> $Destination" }
    $global:LASTEXITCODE = 0
}

function New-CmdLauncher([string] $Path, [string] $Arguments) {
    $lines = @(
        '@echo off',
        'setlocal',
        'rem Resolve Node.js: bundled payload first, then fall back to PATH',
        'if exist "%~dp0payload\node\node.exe" (',
        '    set "NODE=%~dp0payload\node\node.exe"',
        ') else (',
        '    set "NODE=node"',
        ')',
        'set "CLI=%~dp0payload\harness\lib\bin.js"',
        'if not exist "%CLI%" (',
        '    echo ERROR: DSH runtime not found at %CLI%',
        '    pause',
        '    exit /b 1',
        ')',
        '"%NODE%" "%CLI%" ' + $Arguments + ' %*'
    )
    Set-Content -LiteralPath $Path -Value ($lines -join "`r`n") -Encoding ASCII
}

Write-Host ""
Write-Host "==================================================================" -ForegroundColor Cyan
Write-Host "  PINNACLE AI AGENT - All-in-One offline setup" -ForegroundColor Cyan
Write-Host "==================================================================" -ForegroundColor Cyan
Write-Host "  Install root: $Root"
Write-Host ""

Assert-Payload $Payload
Assert-Payload (Join-Path $Payload 'harness\lib\bin.js')
Assert-Payload (Join-Path $Payload 'node\node.exe')

$NodeExe = Join-Path $Payload 'node\node.exe'
$env:PATH = "$(Join-Path $Payload 'node');$(Join-Path $env:USERPROFILE '.local\bin');$env:PATH"
$env:DSH_HOME = Join-Path $env:USERPROFILE '.dsh'

# -----------------------------------------------------------------------------
# 1. Python tools (AutoCAD + Rhino) from the bundled wheelhouse
# -----------------------------------------------------------------------------
Write-Step 'Preparing bundled Python runtimes'
$Python = Join-Path $Payload 'python\python.exe'
$Wheels = Join-Path $Payload 'wheels'
Assert-Payload $Python
Assert-Payload $Wheels

$binDir = Join-Path $env:USERPROFILE '.local\bin'
New-Item -ItemType Directory -Force -Path $binDir | Out-Null

function Install-PythonTool {
    param(
        [string] $Name,
        [string] $Version,
        [string] $Venv,
        [string[]] $Scripts
    )
    $venvPython = Join-Path $Venv 'Scripts\python.exe'
    $marker = Join-Path $Venv '.pinnacle-ready'
    if (-not (Test-Path -LiteralPath $marker)) {
        if (Test-Path -LiteralPath $Venv) { Remove-Item -LiteralPath $Venv -Recurse -Force }
        & $Python -m venv $Venv
        if ($LASTEXITCODE -ne 0) { throw "Could not create the virtual environment for $Name." }
        & $venvPython -m pip install --no-index --find-links $Wheels --only-binary=:all: --disable-pip-version-check "$Name==$Version"
        if ($LASTEXITCODE -ne 0) { throw "Offline install failed for $Name." }
        Set-Content -LiteralPath $marker -Value $Version -Encoding ASCII
    }
    foreach ($script in $Scripts) {
        $source = Join-Path $Venv "Scripts\$script"
        if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination (Join-Path $binDir $script) -Force }
    }
}

Install-PythonTool -Name 'autocad-mcp-pro' -Version '1.8.0' -Venv (Join-Path $Root 'runtime\autocad') -Scripts @('autocad-mcp.exe', 'autocad-mcp-pro.exe')
Install-PythonTool -Name 'rhino3dm-mcp' -Version '0.7.0' -Venv (Join-Path $Root 'runtime\rhino') -Scripts @('rhino-mcp.exe', 'rhino3dm-mcp.exe')

# Bundle uv next to the launchers; it is not needed at runtime but ships for
# future offline tool installs.
foreach ($tool in @('uv.exe', 'uvx.exe')) {
    $source = Join-Path $Payload "uv\$tool"
    if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination (Join-Path $binDir $tool) -Force }
}
Record-Step 'Python runtimes' 'ok' 'autocad-mcp-pro 1.8.0, rhino3dm-mcp 0.7.0, uv'

# -----------------------------------------------------------------------------
# 2. MCP server binaries
# -----------------------------------------------------------------------------
Write-Step 'Installing MCP servers'
$serverTargets = @(
    @{ Source = (Join-Path $Payload 'servers\rvt');      Destination = (Join-Path $env:LOCALAPPDATA 'Bimwright\rvt-mcp\server\current') },
    @{ Source = (Join-Path $Payload 'servers\navis');    Destination = (Join-Path $env:LOCALAPPDATA 'NavisHelper\McpServer') },
    @{ Source = (Join-Path $Payload 'servers\civil3d');  Destination = (Join-Path $env:APPDATA      'MCP Civil 3D') },
    @{ Source = (Join-Path $Payload 'servers\sketchup'); Destination = (Join-Path $env:LOCALAPPDATA 'Programs\SketchUp MCP') }
)
foreach ($target in $serverTargets) {
    if (-not (Test-Path -LiteralPath $target.Source)) {
        Write-Host "  - skipped (not bundled): $($target.Source)" -ForegroundColor Yellow
        continue
    }
    Copy-Tree $target.Source $target.Destination
    Write-Host "  [ok] $($target.Destination)" -ForegroundColor Green
}
$serverCount = @($serverTargets | Where-Object { Test-Path -LiteralPath $_.Source }).Count
Record-Step 'MCP servers' 'ok' "$serverCount/4 bundled servers installed"

# -----------------------------------------------------------------------------
# 3. Host application add-ins
# -----------------------------------------------------------------------------
Write-Step 'Installing CAD/BIM host add-ins'
$addins = Join-Path $Payload 'addins'
$addinStatus = 'skipped'
if (Test-Path -LiteralPath $addins) {
    . (Join-Path $Payload 'setup\plugins.ps1')
    Install-Plugins -RepoRoot $Root -AddinsDir $addins -WhatIf:$false
    $addinStatus = 'ok'
}
else {
    Write-Host '  - no add-in payload found, skipping' -ForegroundColor Yellow
}
Record-Step 'Host add-ins' $addinStatus

# -----------------------------------------------------------------------------
# 3b. Installed plugins (PINNACLE AI AGENT plugins / extensions)
# -----------------------------------------------------------------------------
Write-Step 'Installing PINNACLE AI AGENT plugins'
$pluginStatus = 'skipped'
$pluginSource = Join-Path $Payload 'plugins'
if (Test-Path -LiteralPath $pluginSource) {
    $pluginsDir = Join-Path $env:USERPROFILE '.dsh\plugins'
    New-Item -ItemType Directory -Force -Path $pluginsDir | Out-Null
    Copy-Tree $pluginSource $pluginsDir
    Write-Host "  [ok] plugins -> $pluginsDir" -ForegroundColor Green
    $pluginStatus = 'ok'
}
else {
    Write-Host '  - no plugins payload found, skipping' -ForegroundColor Yellow
}
Record-Step 'Installed plugins' $pluginStatus

# -----------------------------------------------------------------------------
# 4. PINNACLE hub package + DSH web profile
# -----------------------------------------------------------------------------
Write-Step 'Installing PINNACLE hub and web profile'
$hubStatus = 'skipped'
$hubSource = Join-Path $Payload 'hub'
if (Test-Path -LiteralPath $hubSource) {
    $installerDir = Join-Path $env:USERPROFILE '.dsh\installers\pinnacle-mcp-hub\0.1.4'
    New-Item -ItemType Directory -Force -Path $installerDir | Out-Null
    Get-ChildItem -LiteralPath $hubSource -Filter '*.tgz' -File -ErrorAction SilentlyContinue |
        ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $installerDir -Force }
    Get-ChildItem -LiteralPath $hubSource -Filter 'latest.json' -File -ErrorAction SilentlyContinue |
        ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $installerDir -Force }
    Write-Host "  [ok] hub tarballs -> $installerDir" -ForegroundColor Green
    $hubStatus = 'ok'
}

$profileSource = Join-Path $Payload 'profile\web'
$profileTarget = Join-Path $env:USERPROFILE '.dsh\profiles\web'
$profileStatus = 'skipped'
if (Test-Path -LiteralPath $profileSource) {
    if ($Force -or -not (Test-Path -LiteralPath $profileTarget)) {
        Copy-Tree $profileSource $profileTarget
        Write-Host "  [ok] web profile -> $profileTarget" -ForegroundColor Green
        $profileStatus = 'ok'
    }
    else {
        Write-Host "  - existing web profile preserved: $profileTarget" -ForegroundColor DarkGray
        $profileStatus = 'preserved'
    }
}
Record-Step 'PINNACLE hub + profile' "$hubStatus / $profileStatus"

# -----------------------------------------------------------------------------
# 5. Client configuration (PINNACLE / OpenCode / Claude / ChatGPT)
# -----------------------------------------------------------------------------
Write-Step 'Configuring MCP clients'
. (Join-Path $Payload 'setup\clients.ps1')
Install-Clients -RepoRoot $Root -ForceClientConfig
Record-Step 'Client configuration' 'ok' 'PINNACLE, OpenCode, Claude, ChatGPT'

# -----------------------------------------------------------------------------
# 6. Launchers and desktop shortcut
# -----------------------------------------------------------------------------
Write-Step 'Creating launchers'
$webLauncher = Join-Path $Root 'Pinnacle AI Agent.cmd'
$cliLauncher = Join-Path $Root 'Pinnacle AI Agent CLI.cmd'
New-CmdLauncher $webLauncher 'web --port 0'
New-CmdLauncher $cliLauncher ''
Record-Step 'Launchers' 'ok' "$webLauncher, $cliLauncher"
Write-Host "  [ok] $webLauncher" -ForegroundColor Green
Write-Host "  [ok] $cliLauncher" -ForegroundColor Green

if (-not $NoShortcuts) {
    $desktop = [Environment]::GetFolderPath('Desktop')
    $shortcutPath = Join-Path $desktop 'Pinnacle AI Agent.lnk'
    try {
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($shortcutPath)
        $shortcut.TargetPath = $webLauncher
        $shortcut.WorkingDirectory = $Root
        $shortcut.IconLocation = "$NodeExe,0"
        $shortcut.Description = 'Pinnacle AI Agent - offline AEC MCP bundle'
        $shortcut.Save()
        Record-Step 'Desktop shortcut' 'ok' $shortcutPath
        Write-Host "  [ok] desktop shortcut: $shortcutPath" -ForegroundColor Green
    }
    catch {
        Record-Step 'Desktop shortcut' 'skipped' $_.Exception.Message
        Write-Host "  [warn] desktop shortcut failed: $shortcutPath" -ForegroundColor Yellow
        Write-Host "         $($_.Exception.Message)" -ForegroundColor DarkGray
    }
}

# -----------------------------------------------------------------------------
# 7. Verification
# -----------------------------------------------------------------------------
if (-not $SkipVerify) {
    Write-Step 'Verifying every MCP server (JSON-RPC initialize + tools/list)'
    . (Join-Path $Payload 'setup\verify.ps1')
    Verify-Servers
    Record-Step 'Server verification' 'ok'
}
else {
    Record-Step 'Server verification' 'skipped'
}

Write-Host ""
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "  Installation complete" -ForegroundColor Green
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "  SUMMARY"
Write-Host "  ----------"
foreach ($name in $script:StepResults.Keys) {
    $result = $script:StepResults[$name]
    $mark = if ($result.Status -eq 'ok') { '[ok]' } else { '[skip]' }
    $color = if ($result.Status -eq 'ok') { 'Green' } else { 'DarkGray' }
    $detail = if ($result.Detail) { " - $($result.Detail)" } else { '' }
    Write-Host "  $mark $name$detail" -ForegroundColor $color
}
Write-Host ""
Write-Host "  LAUNCH"
Write-Host "  ------"
Write-Host "  Desktop shortcut: Pinnacle AI Agent.lnk"
Write-Host "  Web agent:        $webLauncher"
Write-Host "  CLI:              $cliLauncher"
Write-Host ""
Write-Host "  The web agent runs `dsh web --port 0` (random port, no conflicts on"
Write-Host "  repeated starts). The local URL is printed on startup."
Write-Host ""
Write-Host "  Log:              $LogPath"
Write-Host ""
Write-Host "  Start the CAD/BIM application before calling its MCP tools."
Write-Host ""

if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
