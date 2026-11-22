# =============================================================================
# Build the single-file, fully offline Pinnacle AI Agent installer.
#
# Usage:
#   .\build-allinone.ps1                 # stage + compress + build the EXE
#   .\build-allinone.ps1 -SkipCompress   # stage only, keep the payload folder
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
    [switch] $SkipCompress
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

function Write-Step([string] $Message) {
    Write-Host ""
    Write-Host "== $Message" -ForegroundColor Cyan
}

function Copy-Dir([string] $Source, [string] $Destination, [string[]] $ExcludeDirs = @(), [string[]] $ExcludeFiles = @()) {
    if (-not (Test-Path -LiteralPath $Source)) { throw "Source not found: $Source" }
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    $arguments = @($Source, $Destination, '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:1', '/W:1')
    if ($ExcludeDirs.Count -gt 0) { $arguments += '/XD'; $arguments += $ExcludeDirs }
    if ($ExcludeFiles.Count -gt 0) { $arguments += '/XF'; $arguments += $ExcludeFiles }
    & robocopy @arguments | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE): $Source -> $Destination" }
    $global:LASTEXITCODE = 0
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
            $cmd -like '*dsh*web*' -or
            $cmd -like '*apps\cli\src\bin.ts*'
        } |
        Select-Object ProcessId, CommandLine
    if ($candidates) {
        Write-Host ""
        Write-Host "  Stopping $($candidates.Count) lingering node/dsh process(es) ..." -ForegroundColor Yellow
        $candidates | ForEach-Object {
            try {
                Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop | Out-Null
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

foreach ($required in @($SevenZip, (Join-Path $Here 'tools\7zip\app\7za.exe'))) {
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

# --- Agent runtime (pnpm deploy output + the workspace packages it omits) ----
Write-Step 'Staging the agent runtime (published @deepseek-ai/dsh package)'
$npmHarness = Join-Path $env:TEMP 'harness-npm\node_modules\@deepseek-ai\dsh'
if (-not (Test-Path -LiteralPath $npmHarness)) {
    throw "Published @deepseek-ai/dsh package not found at $npmHarness. Run:\n  npm install --no-audit --no-fund --no-progress @deepseek-ai/dsh@0.2.2-rc.3"
}
$harnessTarget = Join-Path $Payload 'harness'

# Copy the @deepseek-ai/dsh package itself.
Copy-Dir $npmHarness (Join-Path $harnessTarget 'node_modules\@deepseek-ai\dsh')

# Its @deepseek-ai/* dependencies sit alongside it in node_modules; hoist them
# into the same layout so all relative imports resolve (hoisted style).
# $depDir is ...\node_modules\@deepseek-ai, whose children are dsh, dsh-app-boot,
# dsh-base, etc. (the @deepseek-ai/ scope is the parent dir name).
$depDir = Split-Path -Parent $npmHarness
Get-ChildItem -LiteralPath $depDir -Directory | ForEach-Object {
    $target = Join-Path $harnessTarget "node_modules\@deepseek-ai\$($_.Name)"
    if ($_.Name -eq 'dsh') { return } # already copied above
    Copy-Dir $_.FullName $target
}

# Top-level deps of the package (commander, js-yaml, node-addon-require-builtin).
# $depDir is ...\node_modules\@deepseek-ai; its parent is ...\node_modules.
$topLevelNodeModules = Split-Path -Parent $depDir
foreach ($dep in @('commander', 'js-yaml', 'node-addon-require-builtin')) {
    $source = Join-Path $topLevelNodeModules $dep
    if (Test-Path -LiteralPath $source) {
        Copy-Dir $source (Join-Path $harnessTarget "node_modules\$dep")
    }
}

# Bin.js shim so `dsh` resolves to the CLI entry point (matches the deploy
# layout where lib\bin.js is the bootable entry). bin.js imports a sibling
# bundle, so copy the whole lib/ folder.
if (-not (Test-Path -LiteralPath (Join-Path $harnessTarget 'lib\bin.js'))) {
    New-Item -ItemType Directory -Force -Path (Join-Path $harnessTarget 'lib') | Out-Null
    Get-ChildItem -LiteralPath (Join-Path $harnessTarget 'node_modules\@deepseek-ai\dsh\lib') -File | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $harnessTarget 'lib') -Force
    }
    New-Item -ItemType Directory -Force -Path (Join-Path $harnessTarget 'apps\cli\lib') | Out-Null
    Get-ChildItem -LiteralPath (Join-Path $harnessTarget 'node_modules\@deepseek-ai\dsh\lib') -File | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $harnessTarget 'apps\cli\lib') -Force
    }
}

Write-Host "  [ok] harness ($([math]::Round(((Get-ChildItem $harnessTarget -Recurse -File | Measure-Object Length -Sum).Sum / 1MB), 1)) MB)" -ForegroundColor Green

# --- Node.js runtime ---------------------------------------------------------
Write-Step 'Staging Node.js'
Copy-Dir (Join-Path $env:ProgramFiles 'nodejs') (Join-Path $Payload 'node')
Write-Host "  [ok] node" -ForegroundColor Green

# --- Python + wheels ---------------------------------------------------------
Write-Step 'Staging Python and the offline wheelhouse'
$pythonSource = Join-Path $env:APPDATA 'uv\python\cpython-3.11.15-windows-x86_64-none'
Copy-Dir $pythonSource (Join-Path $Payload 'python')
$wheelSource = Join-Path $Here 'allinone\payload\wheels'
if (-not (Test-Path -LiteralPath $wheelSource)) { throw "Wheelhouse not found: $wheelSource" }
Copy-Dir $wheelSource (Join-Path $Payload 'wheels')
foreach ($tool in @('uv.exe', 'uvx.exe')) {
    $source = Join-Path $env:USERPROFILE ".local\bin\$tool"
    if (Test-Path -LiteralPath $source) {
        New-Item -ItemType Directory -Force -Path (Join-Path $Payload 'uv') | Out-Null
        Copy-Item -LiteralPath $source -Destination (Join-Path $Payload "uv\$tool") -Force
    }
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
    Copy-Dir $server.Source (Join-Path $Payload "servers\$($server.Name)") @() @('unins000.dat', 'unins000.exe', '*.log')
    Write-Host "  [ok] $($server.Name)" -ForegroundColor Green
}

# --- Host add-ins ------------------------------------------------------------
Write-Step 'Staging host add-ins'
$addinSource = Join-Path $RepoRoot 'release-assets\addins'
if (-not (Test-Path -LiteralPath $addinSource)) {
    throw "Add-in staging folder not found: $addinSource. Run setup\package-addins.ps1 first."
}
Copy-Dir $addinSource (Join-Path $Payload 'addins')
Write-Host "  [ok] add-ins" -ForegroundColor Green

# --- PINNACLE hub + pack -----------------------------------------------------
Write-Step 'Staging the PINNACLE hub'
Copy-Dir (Join-Path $RepoRoot 'PINNACLE-MCP-HUB') (Join-Path $Payload 'hub') @('dist', 'sandbox', '.git') @('*.log', '.env', '.env.*')
Copy-Dir (Join-Path $RepoRoot 'pack-aec') (Join-Path $Payload 'pack-aec')
$hubDist = Join-Path $RepoRoot 'PINNACLE-MCP-HUB\dist'
foreach ($asset in @('mcp-hub-0.1.4.tgz', 'pack-aec-0.1.4.tgz', 'latest.json')) {
    $source = Join-Path $hubDist $asset
    if (Test-Path -LiteralPath $source) {
        Copy-Item -LiteralPath $source -Destination (Join-Path $Payload 'hub') -Force
    }
}
Write-Host "  [ok] hub + pack-aec" -ForegroundColor Green

# --- DSH web profile ---------------------------------------------------------
# The profile is pure configuration: its bundles (@deepseek-ai/dsh-base and
# @deepseek-ai/dsh-web-app) resolve from the shipped runtime, so no profile
# node_modules are staged. These files are the dsh 0.2.2-rc.3 template.
Write-Step 'Staging the DSH web profile'
$profileTarget = Join-Path $Payload 'profile\web'
New-Item -ItemType Directory -Force -Path $profileTarget | Out-Null
$profilePackage = @'
{
  "name": "dsh-profile-web",
  "private": true,
  "dependencies": {},
  "dsh": {
    "profile": {
      "bundles": [
        "@deepseek-ai/dsh-base",
        "@deepseek-ai/dsh-web-app"
      ]
    }
  }
}
'@
Set-Content -LiteralPath (Join-Path $profileTarget 'package.json') -Value $profilePackage -Encoding UTF8
Set-Content -LiteralPath (Join-Path $profileTarget 'cordis.yml') -Value "# dsh profile root - an empty entry list. The tree is composed as patches:`r`n# each bundle in package.json's dsh.profile.bundles, then cordis.patch.yml, then any`r`n# --patch overlays. Edit cordis.patch.yml, not this file.`r`n[]" -Encoding UTF8
Set-Content -LiteralPath (Join-Path $profileTarget 'cordis.patch.yml') -Value "# Your patch layer for this dsh profile, applied after every bundle layer:`r`n# a top-level YAML array of loader patch entries (id-targeted config`r`n# overrides, disables, and insert lists; ``!!js`` expressions allowed).`r`n[]" -Encoding UTF8
Set-Content -LiteralPath (Join-Path $profileTarget 'pnpm-workspace.yaml') -Value "packages:`r`n  - .`r`n`r`nnodeLinker: hoisted`r`nautoInstallPeers: false" -Encoding UTF8
Write-Host "  [ok] web profile template" -ForegroundColor Green

# --- Setup scripts + docs ----------------------------------------------------
Write-Step 'Staging setup scripts and docs'
Copy-Dir (Join-Path $RepoRoot 'setup') (Join-Path $Payload 'setup') @() @('*.log')
Copy-Item -LiteralPath (Join-Path $RepoRoot 'setup.ps1') -Destination (Join-Path $Payload 'setup\setup.ps1') -Force
foreach ($doc in @('README.md', 'LICENSE', 'PROJECT.md')) {
    $source = Join-Path $RepoRoot $doc
    if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination (Join-Path $Payload $doc) -Force }
}

# --- Offline installer entrypoint -------------------------------------------
Copy-Item -LiteralPath (Join-Path $Here 'allinone\install.ps1') -Destination (Join-Path $Stage 'install.ps1') -Force

# --- Secret hygiene ----------------------------------------------------------
# Only real credential stores are dropped. Source files such as
# node_modules\...\credentials.js and python\...\cacert.pem must stay.
Write-Step 'Checking for secrets'
$secretNamePattern = '^(\.env|\.env\..+|\.credentials\.ya?ml|credentials\.ya?ml|id_rsa|id_ed25519|.*\.pem|.*\.key|.*\.pfx|.*\.p12|service-account\.json|opencode\.json)$'
$forbidden = Get-ChildItem -LiteralPath $Stage -Recurse -File -Force -ErrorAction SilentlyContinue |
    Where-Object {
        if ($_.FullName -match '\\node_modules\\|\\site-packages\\|\\payload\\python\\') { return $false }
        return ($_.Name -match $secretNamePattern)
    }
if ($forbidden) {
    $forbidden | ForEach-Object { Write-Host "  removing: $($_.FullName)" -ForegroundColor Yellow; Remove-Item -LiteralPath $_.FullName -Force }
}
$stageMb = [math]::Round(((Get-ChildItem -LiteralPath $Stage -Recurse -File -Force | Measure-Object Length -Sum).Sum / 1MB), 1)
Write-Host "  stage size: $stageMb MB" -ForegroundColor Green

if ($SkipCompress) {
    Write-Host ""
    Write-Host "Stage ready: $Stage" -ForegroundColor Green
    return
}

# --- Compress + self-extracting EXE -----------------------------------------
Write-Step 'Compiling the self-extracting stub'
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc)) { throw "The .NET Framework C# compiler was not found at $csc." }
$stubSource = Join-Path $Here 'allinone\sfx\Program.cs'
$stubExe = Join-Path $Here 'allinone\sfx\sfx-stub.exe'
$sevenZa = Join-Path $Here 'tools\7zip\app\7za.exe'
if (-not (Test-Path -LiteralPath $sevenZa)) { throw "7za.exe not found at $sevenZa." }
if (Test-Path -LiteralPath $stubExe) { Remove-Item -LiteralPath $stubExe -Force }
& $csc /nologo /target:exe /platform:anycpu /optimize+ "/out:$stubExe" "/resource:$sevenZa,SevenZip" $stubSource
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $stubExe)) { throw "Compiling the SFX stub failed ($LASTEXITCODE)." }
Write-Host "  [ok] stub ($([math]::Round((Get-Item $stubExe).Length / 1KB, 0)) KB)" -ForegroundColor Green

Write-Step 'Compressing the payload (7-Zip LZMA2 solid)'
$archive = Join-Path $Here 'allinone\payload.7z'
if (Test-Path -LiteralPath $archive) { Remove-Item -LiteralPath $archive -Force }
& $SevenZip a -t7z -m0=lzma2 -mx=5 -md=32m -mfb=64 -ms=on -mmt=on "$archive" "$Stage\*"
if ($LASTEXITCODE -ne 0) { throw "7-Zip compression failed ($LASTEXITCODE)." }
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

$exeMb = [math]::Round((Get-Item -LiteralPath $OutputExe).Length / 1MB, 1)
Write-Host ""
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "  Build complete" -ForegroundColor Green
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "  EXE:  $OutputExe"
Write-Host "  Size: $exeMb MB"
Write-Host ""
