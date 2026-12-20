# =============================================================================
# Build the single-file, fully offline Pinnacle AI Agent installer.
#
# Usage:
#   .\build-allinone.ps1                 # stage + compress + build the EXE
#   .\build-allinone.ps1 -SkipCompress   # stage only, keep the payload folder
#   .\build-allinone.ps1 -SkipBuildCheck # reuse artifacts when the aggregate check is already known broken
#
# Output:
#   installer\output\Pinnacle-AI-Agent-AllInOne.exe
#
# The EXE is a 7-Zip self-extracting archive. It extracts to
# %LOCALAPPDATA%\PINNACLE\AllInOne and runs install.ps1 from there, so the
# extraction directory is also the permanent install directory.
# =============================================================================
[CmdletBinding()]
param(
    [switch] $SkipCompress,
    [switch] $SkipBuildCheck
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$Here = $PSScriptRoot
$RepoRoot = (Get-Item $Here).Parent.FullName
$Stage = Join-Path $Here 'allinone\stage'
$Payload = Join-Path $Stage 'payload'
$OutputDir = Join-Path $Here 'output'
$OutputExe = Join-Path $OutputDir 'Pinnacle-AI-Agent-AllInOne.exe'
$SevenZip = Join-Path $Here 'tools\7zip\app\7z.exe'
$Tar = Join-Path $env:WINDIR 'System32\tar.exe'
$HarnessRoot = Join-Path $RepoRoot 'deepseek-harness'
$NodeExe = Join-Path $env:ProgramFiles 'nodejs\node.exe'
$PnpmScript = Join-Path $HarnessRoot 'node_modules\pnpm\bin\pnpm.cjs'
$TsxScript = Join-Path $HarnessRoot 'node_modules\tsx\dist\cli.mjs'
$RuntimeScript = Join-Path $Here 'package-runtime.mts'

function Write-Step([string] $Message) {
    Write-Host ""
    Write-Host "== $Message" -ForegroundColor Cyan
}

function Invoke-HarnessNode([string[]] $Arguments) {
    $label = ($Arguments | Select-Object -First 2) -join ' '
    & $NodeExe $Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "Harness command failed ($LASTEXITCODE): $label"
    }
}

Write-Host ""
Write-Host "==================================================================" -ForegroundColor Cyan
Write-Host "  Building Pinnacle AI Agent All-in-One (offline)" -ForegroundColor Cyan
Write-Host "==================================================================" -ForegroundColor Cyan
Write-Host "  Repo root: $RepoRoot"
Write-Host "  Stage:     $Stage"

# --- Pre-build cleanup: stop lingering node/dsh processes ----------------
# These lock stage\payload\node\node.exe and block stage removal.
function Stop-LingeringProcesses {
    $candidates = Get-CimInstance Win32_Process -Filter "Name='node.exe'" -ErrorAction SilentlyContinue |
        Where-Object {
            $cmd = $_.CommandLine
            $cmd -like '*allinone\stage\payload\node*' -or
            $cmd -like '*allinone/stage/payload/node*' -or
            $cmd -like '*dsh*web*' -or
            $cmd -like '*apps\cli\src\bin.ts*' -or
            $cmd -like '*apps/cli/src/bin.ts*' -or
            $cmd -like '*dsh-computer-use-win-my*'
        } |
        Select-Object ProcessId, CommandLine
    $candidateList = @($candidates)
    if ($candidateList.Count -gt 0) {
        Write-Host ""
        Write-Host "  Stopping $($candidateList.Count) lingering node/dsh process(es) ..." -ForegroundColor Yellow
        $candidateList | ForEach-Object {
            try {
                & taskkill.exe /PID $_.ProcessId /T /F | Out-Null
                Write-Host "    stopped PID $($_.ProcessId)" -ForegroundColor DarkGray
            }
            catch {
                Write-Host "    could not stop PID $($_.ProcessId): $($_.Exception.Message)" -ForegroundColor DarkGray
            }
        }
        Start-Sleep -Seconds 2
    }
}

Stop-LingeringProcesses

foreach ($required in @($SevenZip, $Tar, (Join-Path $Here 'tools\7zip\app\7za.exe'))) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "7-Zip is not available at $required. Run the 7-Zip setup from installer\tools first."
    }
}

# Robustly clear any previous stage (native modules like koffi.node can be
# briefly locked while a prior build process exits). Fall back to cmd rmdir.
function Clear-Stage([string] $Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    for ($i = 1; $i -le 6; $i++) {
        try {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
            return
        }
        catch {
            Start-Sleep -Milliseconds 750
        }
    }
    # Fallback: cmd rmdir is less fussy about locked native binaries.
    & cmd /c "rmdir /s /q `"$Path`"" | Out-Null
    if (Test-Path -LiteralPath $Path) { throw "Could not clear previous stage: $Path" }
}

Clear-Stage $Stage
New-Item -ItemType Directory -Force -Path $Payload, $OutputDir | Out-Null

# --- Agent runtime (local deepseek-harness build - PINNACLE AI AGENT) ----
Write-Step 'Building deepseek-harness from local source (PINNACLE AI AGENT)'
$harnessTarget = Join-Path $Payload 'harness'

foreach ($required in @($NodeExe, $PnpmScript, $TsxScript, $RuntimeScript)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "Required build tool not found: $required"
    }
}

if (-not (Test-Path -LiteralPath (Join-Path $HarnessRoot 'node_modules'))) {
    Write-Host "  Running the repository-pinned pnpm install ..." -ForegroundColor Cyan
    Push-Location -LiteralPath $HarnessRoot
    try {
        Invoke-HarnessNode -Arguments @($PnpmScript, 'install', '--no-frozen-lockfile')
    }
    finally { Pop-Location }
}

Push-Location -LiteralPath $HarnessRoot
try {
    Write-Host "  Running pnpm run build:artifacts ..." -ForegroundColor Cyan
    Invoke-HarnessNode -Arguments @($PnpmScript, 'run', 'build:artifacts')

    if ($SkipBuildCheck) {
        Write-Host "  Skipping build:check by explicit request." -ForegroundColor Yellow
    }
    else {
        Write-Host "  Running pnpm run build:check ..." -ForegroundColor Cyan
        Invoke-HarnessNode -Arguments @($PnpmScript, 'run', 'build:check')
    }

    Write-Host "  Deploying the complete production runtime closure ..." -ForegroundColor Cyan
    $deployPnpmfile = Join-Path $HarnessRoot 'scripts\python-runtime-deploy.pnpmfile.mjs'
    Invoke-HarnessNode -Arguments @(
        $PnpmScript,
        '--filter', 'dsh-python-runtime-closure', 'deploy', '--prod',
        '--config.allow-unused-patches=true',
        '--config.node-linker=hoisted',
        "--config.pnpmfile=$deployPnpmfile",
        '--config.link-workspace-packages=true',
        '--config.hoist-workspace-packages=false',
        $harnessTarget
    )
}
finally { Pop-Location }

Invoke-HarnessNode -Arguments @(
    $TsxScript, $RuntimeScript, 'harness', $harnessTarget,
    $env:USERPROFILE, $RepoRoot, $env:TEMP
)
$harnessSize = [math]::Round(((Get-ChildItem -LiteralPath $harnessTarget -Recurse -File | Measure-Object Length -Sum).Sum / 1MB), 1)
Write-Host "  [ok] harness ($harnessSize MB)" -ForegroundColor Green

# --- Node.js runtime ---------------------------------------------------------
Write-Step 'Staging Node.js'
Copy-Item -LiteralPath (Join-Path $env:ProgramFiles 'nodejs') -Destination (Join-Path $Payload 'node') -Recurse -Force -ErrorAction Stop
Write-Host "  [ok] node" -ForegroundColor Green

# --- Python + wheels ---------------------------------------------------------
Write-Step 'Staging Python and the offline wheelhouse'
$pythonSource = Join-Path $env:APPDATA 'uv\python\cpython-3.11.15-windows-x86_64-none'
Copy-Item -LiteralPath $pythonSource -Destination (Join-Path $Payload 'python') -Recurse -Force -ErrorAction Stop
$wheelSource = Join-Path $Here 'allinone\payload\wheels'
if (-not (Test-Path -LiteralPath $wheelSource)) { throw "Wheelhouse not found: $wheelSource" }
Copy-Item -LiteralPath $wheelSource -Destination (Join-Path $Payload 'wheels') -Recurse -Force -ErrorAction Stop
foreach ($tool in @('uv.exe', 'uvx.exe')) {
    $command = Get-Command $tool -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $command) { throw "Required offline tool not found: $tool" }
    New-Item -ItemType Directory -Force -Path (Join-Path $Payload 'uv') | Out-Null
    Copy-Item -LiteralPath $command.Source -Destination (Join-Path $Payload "uv\$tool") -Force
}
Write-Host "  [ok] python + wheels + uv" -ForegroundColor Green

# --- MCP server binaries -----------------------------------------------------
Write-Step 'Staging MCP server binaries'
$servers = @(
    @{ Source = (Join-Path $env:LOCALAPPDATA 'Bimwright\rvt-mcp\server\current'); Name = 'rvt' },
    @{ Source = (Join-Path $env:LOCALAPPDATA 'NavisHelper\McpServer');              Name = 'navis' },
    @{ Source = (Join-Path $env:APPDATA      'MCP Civil 3D');                       Name = 'civil3d' },
    @{ Source = (Join-Path $env:LOCALAPPDATA 'Programs\SketchUp MCP');              Name = 'sketchup' }
)
foreach ($server in $servers) {
    if (-not (Test-Path -LiteralPath $server.Source)) { throw "Server source not found: $($server.Source)" }
    Copy-Item -LiteralPath $server.Source -Destination (Join-Path $Payload "servers\$($server.Name)") -Recurse -Force -ErrorAction Stop
    Write-Host "  [ok] $($server.Name)" -ForegroundColor Green
}

# --- Installed plugins ---------------------------------------------------------
Write-Step 'Staging installed plugins'
$pluginSource = Join-Path $HarnessRoot 'plugins'
if (Test-Path -LiteralPath $pluginSource) {
    Copy-Item -LiteralPath $pluginSource -Destination (Join-Path $Payload 'plugins') -Recurse -Force -ErrorAction Stop
    Write-Host "  [ok] plugins" -ForegroundColor Green
}
else {
    Write-Host '  - active plugins are included in the portable profile closure' -ForegroundColor DarkGray
}

# --- Host add-ins ------------------------------------------------------------
Write-Step 'Staging host add-ins'
$addinSource = Join-Path $RepoRoot 'release-assets\addins'
if (-not (Test-Path -LiteralPath $addinSource)) {
    throw "Add-in staging folder not found: $addinSource. Run setup\package-addins.ps1 first."
}
Copy-Item -LiteralPath $addinSource -Destination (Join-Path $Payload 'addins') -Recurse -Force -ErrorAction Stop
Write-Host "  [ok] add-ins" -ForegroundColor Green

# --- PINNACLE hub + pack -----------------------------------------------------
Write-Step 'Staging the verified PINNACLE hub release'
$hubDist = Join-Path $RepoRoot 'PINNACLE-MCP-HUB\dist'
$hubTarget = Join-Path $Payload 'hub'
New-Item -ItemType Directory -Force -Path $hubTarget | Out-Null
foreach ($asset in @('mcp-hub-0.1.4.tgz', 'pack-aec-0.1.4.tgz', 'latest.json')) {
    $source = Join-Path $hubDist $asset
    if (-not (Test-Path -LiteralPath $source)) { throw "Hub release asset not found: $source" }
    Copy-Item -LiteralPath $source -Destination (Join-Path $hubTarget $asset) -Force
}
$latest = Get-Content -LiteralPath (Join-Path $hubTarget 'latest.json') -Raw | ConvertFrom-Json
foreach ($pair in @(
    @{ File = $latest.url; Hash = $latest.sha256 },
    @{ File = $latest.packAec; Hash = $latest.packAecSha256 }
)) {
    $actual = (Get-FileHash -LiteralPath (Join-Path $hubTarget $pair.File) -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $pair.Hash) { throw "Hub asset checksum mismatch: $($pair.File)" }
}

$hubSanitizeRoot = Join-Path $Stage '_hub_sanitize'
New-Item -ItemType Directory -Force -Path $hubSanitizeRoot | Out-Null
foreach ($asset in @($latest.url, $latest.packAec)) {
    $archivePath = Join-Path $hubTarget $asset
    $extractRoot = Join-Path $hubSanitizeRoot ([System.IO.Path]::GetFileNameWithoutExtension($asset))
    New-Item -ItemType Directory -Force -Path $extractRoot | Out-Null
    & $Tar -xf $archivePath -C $extractRoot
    if ($LASTEXITCODE -ne 0) { throw "Could not inspect hub asset: $asset" }
    $packageRoot = Join-Path $extractRoot 'package'
    $releaseJunk = Get-ChildItem -LiteralPath $packageRoot -Recurse -File -Force |
        Where-Object { $_.Extension -in @('.md', '.map') -or $_.Name -in @('package-lock.json', '.npmrc') }
    foreach ($file in $releaseJunk) { Remove-Item -LiteralPath $file.FullName -Force }
    $docsRoot = Join-Path $packageRoot 'docs'
    if (Test-Path -LiteralPath $docsRoot) { Remove-Item -LiteralPath $docsRoot -Recurse -Force }
    Invoke-HarnessNode -Arguments @(
        $TsxScript, $RuntimeScript, 'verify', $packageRoot,
        $env:USERPROFILE, $RepoRoot, $env:TEMP
    )
    Push-Location -LiteralPath $extractRoot
    try {
        & $Tar -czf $archivePath package
        if ($LASTEXITCODE -ne 0) { throw "Could not repack sanitized hub asset: $asset" }
    }
    finally { Pop-Location }
}
$latest.sha256 = (Get-FileHash -LiteralPath (Join-Path $hubTarget $latest.url) -Algorithm SHA256).Hash.ToLowerInvariant()
$latest.packAecSha256 = (Get-FileHash -LiteralPath (Join-Path $hubTarget $latest.packAec) -Algorithm SHA256).Hash.ToLowerInvariant()
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText((Join-Path $hubTarget 'latest.json'), (($latest | ConvertTo-Json -Depth 8) + "`r`n"), $utf8NoBom)
Remove-Item -LiteralPath $hubSanitizeRoot -Recurse -Force
Write-Host "  [ok] hub + pack-aec $($latest.version), sanitized release archives" -ForegroundColor Green

# --- DSH web profile ---------------------------------------------------------
Write-Step 'Staging the complete portable DSH web profile'
$profileModules = Join-Path $env:USERPROFILE '.dsh\profiles\web\node_modules'
$profileTarget = Join-Path $Payload 'profile\web'
if (-not (Test-Path -LiteralPath $profileModules)) { throw "Installed profile modules not found: $profileModules" }
Invoke-HarnessNode -Arguments @(
    $TsxScript, $RuntimeScript, 'profile', $profileModules, $profileTarget,
    $env:USERPROFILE, $RepoRoot, $env:TEMP
)
$profileSize = [math]::Round(((Get-ChildItem -LiteralPath $profileTarget -Recurse -File | Measure-Object Length -Sum).Sum / 1MB), 1)
Write-Host "  [ok] web profile ($profileSize MB, 7 bundles)" -ForegroundColor Green

# --- Setup scripts + docs ----------------------------------------------------
Write-Step 'Staging setup scripts and docs'
Copy-Item -LiteralPath (Join-Path $RepoRoot 'setup') -Destination (Join-Path $Payload 'setup') -Recurse -Force -ErrorAction Stop
Copy-Item -LiteralPath (Join-Path $RepoRoot 'setup.ps1') -Destination (Join-Path $Payload 'setup\setup.ps1') -Force
foreach ($doc in @('README.md', 'LICENSE', 'PROJECT.md')) {
    $source = Join-Path $RepoRoot $doc
    if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination (Join-Path $Payload $doc) -Force }
}

# --- Offline installer entrypoint -------------------------------------------
Copy-Item -LiteralPath (Join-Path $Here 'allinone\install.ps1') -Destination (Join-Path $Stage 'install.ps1') -Force
Copy-Item -LiteralPath (Join-Path $Here 'allinone\catalog.json') -Destination (Join-Path $Stage 'catalog.json') -Force

# Brand icon + logos (for the EXE, window, and footer)
$BrandIcon = Join-Path $RepoRoot 'desktop-app\assets\app_icon.ico'
if (Test-Path -LiteralPath $BrandIcon) {
    Copy-Item -LiteralPath $BrandIcon -Destination (Join-Path $Stage 'app_icon.ico') -Force
    Write-Host "  [ok] brand icon copied" -ForegroundColor Green
}
$FullLogo = Join-Path $RepoRoot 'desktop-app\assets\Pinnacle-Logo.png'
if (Test-Path -LiteralPath $FullLogo) {
    Copy-Item -LiteralPath $FullLogo -Destination (Join-Path $Stage 'full-logo.png') -Force
    Write-Host "  [ok] full logo copied" -ForegroundColor Green
}

# --- Secret and portability hygiene ------------------------------------------
Write-Step 'Checking for secrets and machine-specific paths'
$secretNamePattern = '^(\.env(?:\..+)?|\.credentials\.ya?ml|credentials\.ya?ml|id_rsa|id_ed25519|.*\.key|.*\.pfx|.*\.p12|service-account\.json)$'
$metadataNamePattern = '^(\.npmrc|\.modules\.yaml|\.pnpm-lock\.yaml|\.pnpm-workspace-state-v1\.json|package-lock\.json)$'
$unwanted = Get-ChildItem -LiteralPath $Stage -Recurse -File -Force -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match $secretNamePattern -or $_.Name -match $metadataNamePattern }
foreach ($file in $unwanted) {
    Write-Host "  removing: $($file.FullName)" -ForegroundColor Yellow
    Remove-Item -LiteralPath $file.FullName -Force
}
Invoke-HarnessNode -Arguments @(
    $TsxScript, $RuntimeScript, 'clean', $Stage,
    $env:USERPROFILE, $RepoRoot, $env:TEMP
)
$stageMb = [math]::Round(((Get-ChildItem -LiteralPath $Stage -Recurse -File -Force | Measure-Object Length -Sum).Sum / 1MB), 1)
Write-Host "  stage size: $stageMb MB" -ForegroundColor Green

if ($SkipCompress) {
    Write-Host ""
    Write-Host "Stage ready: $Stage" -ForegroundColor Green
    return
}

# --- Compress + self-extracting EXE -----------------------------------------
Write-Step 'Compiling the self-extracting stub (WPF modern UI)'
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc)) { throw "The .NET Framework C# compiler was not found at $csc." }
$stubSource1 = Join-Path $Here 'allinone\sfx-wpf\Program.cs'
$stubSource2 = Join-Path $Here 'allinone\sfx-wpf\Engine.cs'
$stubExe = Join-Path $Here 'allinone\sfx-wpf\sfx-stub-wpf.exe'
$sevenZa = Join-Path $Here 'tools\7zip\app\7za.exe'
$BrandIcon = Join-Path $RepoRoot 'desktop-app\assets\app_icon.ico'
$CatalogJson = Join-Path $Here 'allinone\catalog.json'
if (-not (Test-Path -LiteralPath $sevenZa)) { throw "7za.exe not found at $sevenZa." }
if (-not (Test-Path -LiteralPath $CatalogJson)) { throw "catalog.json not found at $CatalogJson." }
if (Test-Path -LiteralPath $stubExe) { Remove-Item -LiteralPath $stubExe -Force }

$wpfPath = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\WPF'
$fxPath  = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$cscArgs = @(
    '/nologo', '/target:winexe', '/platform:anycpu', '/optimize+',
    "/out:$stubExe",
    "/reference:$wpfPath\PresentationFramework.dll",
    "/reference:$wpfPath\PresentationCore.dll",
    "/reference:$wpfPath\WindowsBase.dll",
    "/reference:$fxPath\System.Xaml.dll",
    "/resource:$sevenZa,SevenZip",
    "/resource:$CatalogJson,PINNACLE.Installer.catalog.json"
)
if (Test-Path -LiteralPath $BrandIcon) {
    $cscArgs += "/win32icon:$BrandIcon"
    $cscArgs += "/resource:$BrandIcon,app_icon.ico"
}
if (Test-Path -LiteralPath $FullLogo) {
    $cscArgs += "/resource:$FullLogo,PINNACLE.Installer.full-logo.png"
}
$cscArgs += $stubSource1
$cscArgs += $stubSource2

& $csc @cscArgs
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $stubExe)) { throw "Compiling the SFX stub failed ($LASTEXITCODE)." }
Write-Host "  [ok] stub ($([math]::Round((Get-Item $stubExe).Length / 1KB, 0)) KB)" -ForegroundColor Green

Write-Step 'Compressing the payload (7-Zip LZMA2 solid)'
$archive = Join-Path $Here 'allinone\payload.7z'
if (Test-Path -LiteralPath $archive) { Remove-Item -LiteralPath $archive -Force }
& $SevenZip a -t7z -m0=lzma2 -mx=5 -md=32m -mfb=64 -ms=on -mmt=on "$archive" "$Stage\*"
if ($LASTEXITCODE -ne 0) { throw "7-Zip compression failed ($LASTEXITCODE)." }
& $SevenZip t "$archive"
if ($LASTEXITCODE -ne 0) { throw "7-Zip archive verification failed ($LASTEXITCODE)." }
$archiveMb = [math]::Round((Get-Item -LiteralPath $archive).Length / 1MB, 1)
Write-Host "  [ok] payload.7z: $archiveMb MB" -ForegroundColor Green

Write-Step 'Building the single EXE'
if (Test-Path -LiteralPath $OutputExe) { Remove-Item -LiteralPath $OutputExe -Force }
$output = [System.IO.File]::Create($OutputExe)
try {
    foreach ($part in @($stubExe, $archive)) {
        $input = [System.IO.File]::OpenRead($part)
        try { $input.CopyTo($output) } finally { $input.Dispose() }
    }
    # Trailer: the archive length as a little-endian Int64. The stub uses it to
    # locate the payload inside its own file.
    $trailer = [BitConverter]::GetBytes([long](Get-Item -LiteralPath $archive).Length)
    $output.Write($trailer, 0, $trailer.Length)
}
finally { $output.Dispose() }

$exeFile = Get-Item -LiteralPath $OutputExe
$expectedExeSize = (Get-Item -LiteralPath $stubExe).Length + (Get-Item -LiteralPath $archive).Length + 8
if ($exeFile.Length -ne $expectedExeSize) {
    throw "EXE structure mismatch: expected $expectedExeSize bytes, got $($exeFile.Length)."
}
$exeStream = [System.IO.File]::OpenRead($OutputExe)
try {
    $exeStream.Seek(-8, [System.IO.SeekOrigin]::End) | Out-Null
    $trailerBytes = New-Object byte[] 8
    if ($exeStream.Read($trailerBytes, 0, 8) -ne 8) { throw 'Could not read the EXE archive trailer.' }
    $trailerLength = [BitConverter]::ToInt64($trailerBytes, 0)
    if ($trailerLength -ne (Get-Item -LiteralPath $archive).Length) {
        throw "EXE archive trailer mismatch: $trailerLength"
    }
}
finally { $exeStream.Dispose() }
$exeHash = (Get-FileHash -LiteralPath $OutputExe -Algorithm SHA256).Hash.ToLowerInvariant()
$exeMb = [math]::Round($exeFile.Length / 1MB, 1)
Write-Host ""
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "  Build complete" -ForegroundColor Green
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "  EXE:  $OutputExe"
Write-Host "  Size: $exeMb MB"
Write-Host "  SHA256: $exeHash"
Write-Host ""
