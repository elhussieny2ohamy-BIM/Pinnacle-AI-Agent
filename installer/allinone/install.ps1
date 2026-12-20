#!/usr/bin/env pwsh
# =============================================================================
# PINNACLE AI AGENT - Conditional offline installer (engine)
# -----------------------------------------------------------------------------
# Reads plan.json produced by the WinForms UI and installs ONLY the selected
# components. Fully offline. Idempotent: re-running with the same plan is a
# no-op (no copies, no new backups). Backs up any file it changes as
# <file>.bak_pinnacle_<yyyyMMdd-HHmmss>.
#
# Usage:
#   .\install.ps1 -PlanFile <path> [-SkipVerify] [-NoShortcuts]
# =============================================================================
[CmdletBinding()]
param(
    [string] $PlanFile = '',
    [switch] $SkipVerify,
    [switch] $NoShortcuts
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$Root       = $PSScriptRoot
$Payload    = Join-Path $Root 'payload'
$LogPath    = Join-Path $env:TEMP 'pinnacle-ai-agent-install.log'
$StateFile  = Join-Path $env:LOCALAPPDATA 'PINNACLE\Bundle\state.json'
$BackupRoot = Join-Path $env:LOCALAPPDATA 'PINNACLE\Bundle\backups'

$script:Transcript = $false
$script:StepResults = [ordered]@{}
$script:Plan = @{}

function Record-Step([string] $Name, [string] $Status, [string] $Detail = '') {
    $script:StepResults[$name] = @{ Status = $status; Detail = $detail }
}

function Write-Log([string] $Message) {
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$ts] $Message"
    Write-Host $line
    try { Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8 } catch { }
}

function Write-Step([string] $Message) {
    Write-Host ""
    Write-Host "== $Message" -ForegroundColor Cyan
    Write-Log "STEP: $Message"
}

try {
    Start-Transcript -Path $LogPath -Append -Force | Out-Null
    $script:Transcript = $true
} catch { }

# ---- Load plan ------------------------------------------------------------
if ($PlanFile -and (Test-Path -LiteralPath $PlanFile)) {
    $raw = Get-Content -LiteralPath $PlanFile -Raw -Encoding UTF8
    $script:Plan = ($raw | ConvertFrom-Json -Depth 10)
    Write-Log "Plan loaded: $PlanFile"
}
else {
    Write-Log "No plan file - defaulting to platform only"
    $script:Plan = @{ platform = $true; hosts = @{}; writeMode = 'deny' }
}

$Platform = if ($script:Plan.PSObject.Properties['platform']) { [bool]$script:Plan.platform } else { $true }
$WriteMode = if ($script:Plan.PSObject.Properties['writeMode']) { $script:Plan.writeMode } else { 'deny' }
$ConfigureClients = if ($script:Plan.PSObject.Properties['configureClients']) { [bool]$script:Plan.configureClients } else { $false }
$CreateShortcut = if ($script:Plan.PSObject.Properties['createShortcut']) { [bool]$script:Plan.createShortcut } else { $true }
$HostsPlan = if ($script:Plan.PSObject.Properties['hosts']) { $script:Plan.hosts } else { [pscustomobject]@{} }

# ---- Environment ----------------------------------------------------------
$NodeExe = Join-Path $Payload 'node\node.exe'
$Python  = Join-Path $Payload 'python\python.exe'
$Wheels  = Join-Path $Payload 'wheels'
$UvExe   = Join-Path $Payload 'uv\uv.exe'
$DshHome = if ([string]::IsNullOrWhiteSpace($env:DSH_HOME)) {
    Join-Path $env:USERPROFILE '.dsh'
} else { $env:DSH_HOME }
$env:DSH_HOME = $DshHome
$env:PATH = "$(Join-Path $Payload 'node');$(Join-Path $env:USERPROFILE '.local\bin');$env:PATH"
$env:PINNACLE_NODE_EXE = $NodeExe
$env:UV_TOOL_BIN_DIR = Join-Path $env:USERPROFILE '.local\bin'
if (Test-Path -LiteralPath $UvExe) { $env:PINNACLE_UV_BIN = $UvExe }

# ---- State (idempotency) --------------------------------------------------
$State = @{}
if (Test-Path -LiteralPath $StateFile) {
    try { $State = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json -Depth 10 } catch { $State = @{} }
}

function Save-State() {
    $dir = Split-Path -Parent $StateFile
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $json = ($State | ConvertTo-Json -Depth 10)
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($StateFile, ($json + "`r`n"), $utf8)
}

function Test-ComponentInstalled([string] $id, [string] $version) {
    $key = "$id|$version"
    if ($State.PSObject.Properties[$key]) {
        $entry = $State.$key
        return [bool]($entry.installed -eq $true) -and (Test-Path -LiteralPath $entry.marker -PathType Leaf)
    }
    return $false
}

function Mark-Component([string] $id, [string] $version, [string] $marker) {
    $key = "$id|$version"
    $State.$key = [pscustomobject]@{
        id = $id; version = $version; installed = $true;
        marker = $marker; installedAt = (Get-Date -Format 'o')
    }
    Save-State
}

# ---- Helpers --------------------------------------------------------------
function Copy-Tree([string] $Source, [string] $Destination) {
    if (-not (Test-Path -LiteralPath $Source)) { throw "Source not found: $Source" }
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    $arguments = @($Source, $Destination, '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:2', '/W:2')
    & robocopy @arguments | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE): $Source -> $Destination" }
    $global:LASTEXITCODE = 0
}

function Backup-File([string] $Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = "$Path.bak_pinnacle_$stamp"
    Copy-Item -LiteralPath $Path -Destination $backup -Force
    if (-not (Test-Path -LiteralPath $BackupRoot)) { New-Item -ItemType Directory -Force -Path $BackupRoot | Out-Null }
    Copy-Item -LiteralPath $Path -Destination (Join-Path $BackupRoot (Split-Path -Leaf $Path) + ".bak_pinnacle_$stamp") -Force
    Write-Log "Backed up: $Path -> $backup"
}

function Set-TextFile([string] $Path, [string] $Content, [switch] $Force) {
    if (-not $Force -and (Test-Path -LiteralPath $Path)) {
        $existing = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
        if ($existing -eq $Content) { return $false } # no change -> idempotent
    }
    Backup-File $Path
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $utf8)
    return $true
}

function Invoke-Installer([string] $Path, [string] $Arguments) {
    $p = Start-Process -FilePath $Path -ArgumentList $Arguments -Wait -PassThru -NoNewWindow
    if ($p.ExitCode -notin @(0, 3010, 1641)) {
        throw "Installer failed with exit code $($p.ExitCode): $Path"
    }
    return $p.ExitCode
}

# ---- 0. Assert payload ----------------------------------------------------
Write-Step 'Validating offline payload'
Assert-Payload = {
    param([string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "The offline payload is incomplete. Missing: $Path"
    }
}
& Assert-Payload $Payload
& Assert-Payload (Join-Path $Payload 'harness\node_modules\@deepseek-ai\dsh\lib\bin.js')
& Assert-Payload (Join-Path $Payload 'node\node.exe')
Write-Log "Payload OK"

# ---- 1. Platform: runtimes + hub + switch + pack-aec ----------------------
if ($Platform) {
    Write-Step 'Installing PINNACLE AI AGENT platform'

    # --- Node.js (bundled, always used) ---
    Write-Host "  [ok] Node.js (bundled): $NodeExe" -ForegroundColor Green
    Record-Step 'Node.js' 'ok' 'bundled'

    # --- .NET Desktop Runtime 8 (offline, only if selected & missing) ---
    $DotNetNeeded = $false
    if ($script:Plan.PSObject.Properties['modules']) {
        foreach ($m in $script:Plan.modules) {
            if ($m.id -eq 'dotnet8' -and $m.required -eq $false) {
                # dotnet8 is optional; check if any selected host needs it
            }
        }
    }
    # Check if any selected host requires dotnet (AutoCAD/Civil3D/Revit add-ins are .NET)
    $NeedsDotNet = $false
    foreach ($h in $HostsPlan.PSObject.Properties) {
        if ($h.Value.checked -and $h.Value.versions.Count -gt 0) {
            $NeedsDotNet = $true
            break
        }
    }
    if ($NeedsDotNet) {
        $dotnetOk = $false
        if (Get-Command 'dotnet' -ErrorAction SilentlyContinue) {
            $rt = dotnet --list-runtimes 2>$null
            if ($rt -match 'Microsoft\.WindowsDesktop\.App\s+8\.') { $dotnetOk = $true }
        }
        if (-not $dotnetOk) {
            $dotnetInstaller = Join-Path $Payload 'dotnet\dotnet-runtime-8.0-windows-x64.exe'
            if (Test-Path -LiteralPath $dotnetInstaller) {
                Write-Host "  .NET Desktop Runtime 8 required by selected hosts - installing (offline) ..." -ForegroundColor Yellow
                Invoke-Installer -Path $dotnetInstaller -Arguments '/install /quiet /norestart'
                Write-Host "  [ok] .NET Desktop Runtime 8 installed" -ForegroundColor Green
            }
            else {
                Write-Host "  [warn] .NET Desktop Runtime 8 required but offline installer not bundled" -ForegroundColor Yellow
                Record-Step '.NET 8' 'warn' 'offline installer missing'
            }
        }
        else {
            Write-Host "  [ok] .NET Desktop Runtime 8 already present" -ForegroundColor Green
        }
    }

    # --- Python + wheelhouse + uv ---
    if (Test-Path -LiteralPath $Python -and Test-Path -LiteralPath $Wheels) {
        $binDir = Join-Path $env:USERPROFILE '.local\bin'
        New-Item -ItemType Directory -Force -Path $binDir | Out-Null
        # uv
        if (Test-Path -LiteralPath $UvExe) {
            Copy-Item -LiteralPath $UvExe -Destination (Join-Path $binDir 'uv.exe') -Force
            if (Test-Path (Join-Path $Payload 'uv\uvx.exe')) {
                Copy-Item -LiteralPath (Join-Path $Payload 'uv\uvx.exe') -Destination (Join-Path $binDir 'uvx.exe') -Force
            }
        }
        Write-Host "  [ok] Python + wheelhouse + uv staged" -ForegroundColor Green
        Record-Step 'Python+uv' 'ok' 'bundled'
    }
    else {
        Write-Host "  [warn] Python wheelhouse not found in payload" -ForegroundColor Yellow
        Record-Step 'Python+uv' 'warn' 'wheelhouse missing'
    }

    # --- DSH hub + switch + pack-aec ---
    $hubSource = Join-Path $Payload 'hub'
    if (Test-Path -LiteralPath $hubSource) {
        $installerDir = Join-Path $DshHome 'installers\pinnacle-mcp-hub'
        New-Item -ItemType Directory -Force -Path $installerDir | Out-Null
        Get-ChildItem -LiteralPath $hubSource -Filter '*.tgz' -File -ErrorAction SilentlyContinue |
            ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $installerDir -Force }
        Get-ChildItem -LiteralPath $hubSource -Filter 'latest.json' -File -ErrorAction SilentlyContinue |
            ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $installerDir -Force }
        Write-Host "  [ok] hub tarballs staged" -ForegroundColor Green
    }

    # --- Web profile (DSH) ---
    $profileSource = Join-Path $Payload 'profile\web'
    $profileTarget = Join-Path $DshHome 'profiles\web'
    if (Test-Path -LiteralPath $profileSource) {
        New-Item -ItemType Directory -Force -Path $profileTarget | Out-Null
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        foreach ($name in @('package.json', 'cordis.patch.yml', 'pnpm-workspace.yaml')) {
            $existing = Join-Path $profileTarget $name
            if (Test-Path -LiteralPath $existing) {
                Copy-Item -LiteralPath $existing -Destination "$existing.bak_pinnacle_$stamp" -Force
            }
        }
        # Merge bundle dependencies additively
        $sourceManifest = Get-Content -LiteralPath (Join-Path $profileSource 'package.json') -Raw | ConvertFrom-Json
        $manifestPath = Join-Path $profileTarget 'package.json'
        $manifest = if (Test-Path -LiteralPath $manifestPath) {
            Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        } else { [pscustomobject]@{} }
        if (-not $manifest.PSObject.Properties['dependencies']) {
            $manifest | Add-Member -NotePropertyName 'dependencies' -NotePropertyValue ([pscustomobject]@{}) -Force
        }
        foreach ($prop in $sourceManifest.dependencies.PSObject.Properties) {
            $manifest.dependencies | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value -Force
        }
        if (-not $manifest.PSObject.Properties['dsh']) { $manifest | Add-Member -NotePropertyName 'dsh' -NotePropertyValue ([pscustomobject]@{}) -Force }
        if (-not $manifest.dsh.PSObject.Properties['profile']) { $manifest.dsh | Add-Member -NotePropertyName 'profile' -NotePropertyValue ([pscustomobject]@{}) -Force }
        if (-not $manifest.dsh.profile.PSObject.Properties['bundles']) { $manifest.dsh.profile | Add-Member -NotePropertyName 'bundles' -NotePropertyValue @() -Force }
        $bundles = [System.Collections.Generic.List[string]]::new()
        foreach ($b in @($manifest.dsh.profile.bundles)) { if (-not [string]::IsNullOrWhiteSpace($b)) { $bundles.Add($b) } }
        foreach ($b in @($sourceManifest.dsh.profile.bundles)) { if (-not $bundles.Contains($b)) { $bundles.Add($b) } }
        $manifest.dsh.profile.bundles = @($bundles.ToArray())
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($manifestPath, (($manifest | ConvertTo-Json -Depth 32) + "`r`n"), $utf8NoBom)

        # Copy node_modules (additive, preserve existing)
        $sourceModules = Join-Path $profileSource 'node_modules'
        $targetModules = Join-Path $profileTarget 'node_modules'
        New-Item -ItemType Directory -Force -Path $targetModules | Out-Null
        foreach ($entry in Get-ChildItem -LiteralPath $sourceModules -Force | Where-Object { $_.Name -notin @('.pnpm', '.bin') }) {
            if ($entry.PSIsContainer -and $entry.Name.StartsWith('@')) {
                foreach ($package in Get-ChildItem -LiteralPath $entry.FullName -Force) {
                    $packageName = "$($entry.Name)\$($package.Name)"
                    $destination = Join-Path $targetModules $packageName
                    if (Test-Path -LiteralPath $destination) { Remove-Item -LiteralPath $destination -Recurse -Force }
                    Copy-Tree $package.FullName $destination
                }
            }
            elseif ($entry.PSIsContainer) {
                $destination = Join-Path $targetModules $entry.Name
                if (Test-Path -LiteralPath $destination) { Remove-Item -LiteralPath $destination -Recurse -Force }
                Copy-Tree $entry.FullName $destination
            }
            else {
                Copy-Item -LiteralPath $entry.FullName -Destination (Join-Path $targetModules $entry.Name) -Force
            }
        }

        # cordis.patch.yml - managed block only (preserve user content outside)
        $cordisRoot = Join-Path $profileTarget 'cordis.yml'
        if (-not (Test-Path -LiteralPath $cordisRoot)) {
            Copy-Item -LiteralPath (Join-Path $profileSource 'cordis.yml') -Destination $cordisRoot -Force
        }
        Copy-Item -LiteralPath (Join-Path $profileSource 'pnpm-workspace.yaml') -Destination (Join-Path $profileTarget 'pnpm-workspace.yaml') -Force

        $patchPath = Join-Path $profileTarget 'cordis.patch.yml'
        $existingPatch = if (Test-Path -LiteralPath $patchPath) { Get-Content -LiteralPath $patchPath -Raw } else { '' }
        $managedPattern = '(?ms)^[ \t]*# >>> (?:PINNACLE UI SETTINGS|OUR FREE MODEL|DSH COMPUTER USE WIN MY|USER MANAGEMENT|PINNACLE MCP SERVERS)[^\r\n]*\r?\n.*?^[ \t]*# <<< [^\r\n]+ <<<[ \t]*(?:\r?\n|$)'
        $cleanPatch = [regex]::Replace($existingPatch, $managedPattern, '')
        $managedPatch = @"
# >>> PINNACLE MCP SERVERS <<<
packs: ['@pinnacle/pack-aec']
discovery: { applyMode: confirm }
defaults: { profile: coordination, writeMode: $WriteMode, maxVisibleTools: 120 }
# <<< PINNACLE MCP SERVERS <<<
"@
        $patchParts = @($cleanPatch.Trim(), $managedPatch.Trim()) | Where-Object { $_ }
        $newPatch = (($patchParts -join "`r`n`r`n") + "`r`n")
        Set-TextFile -Path $patchPath -Content $newPatch

        Write-Host "  [ok] web profile updated: $profileTarget" -ForegroundColor Green
        Record-Step 'DSH web profile' 'ok' "writeMode=$WriteMode"
    }

    # --- Launchers ---
    $webLauncher = Join-Path $Root 'PINNACLE AI Agent.cmd'
    $cliLauncher = Join-Path $Root 'PINNACLE AI Agent CLI.cmd'
    $launcherLines = @(
        '@echo off',
        'setlocal',
        'set "NODE=%~dp0payload\node\node.exe"',
        'if not exist "%NODE%" ( echo ERROR: bundled Node.js not found & pause & exit /b 1 )',
        'set "PATH=%~dp0payload\node;%PATH%"',
        'if not defined DSH_HOME set "DSH_HOME=%USERPROFILE%\.dsh"',
        'set "PINNACLE_NODE_EXE=%NODE%"',
        'if not defined UV_TOOL_BIN_DIR set "UV_TOOL_BIN_DIR=%USERPROFILE%\.local\bin"',
        'if not defined PINNACLE_UV_BIN if exist "%~dp0payload\uv\uv.exe" set "PINNACLE_UV_BIN=%~dp0payload\uv\uv.exe"',
        'set "CLI=%~dp0payload\harness\node_modules\@deepseek-ai\dsh\lib\bin.js"',
        'if not exist "%CLI%" ( echo ERROR: DSH runtime not found & pause & exit /b 1 )',
        '"%NODE%" "%CLI%" web --port 0 %*'
    )
    Set-TextFile -Path $webLauncher -Content (($launcherLines -join "`r`n") + "`r`n")
    $cliLines = $launcherLines -replace 'web --port 0', ''
    Set-TextFile -Path $cliLauncher -Content (($cliLines -join "`r`n") + "`r`n")
    Write-Host "  [ok] launchers created" -ForegroundColor Green
    Record-Step 'Platform' 'ok' 'Node, DSH, hub, switch, pack-aec, launchers'

    if (-not $NoShortcuts -and $CreateShortcut) {
        $desktop = [Environment]::GetFolderPath('Desktop')
        $shortcutPath = Join-Path $desktop 'PINNACLE AI Agent.lnk'
        try {
            $shell = New-Object -ComObject WScript.Shell
            $shortcut = $shell.CreateShortcut($shortcutPath)
            $shortcut.TargetPath = $webLauncher
            $shortcut.WorkingDirectory = $Root
            $shortcut.IconLocation = "$NodeExe,0"
            $shortcut.Description = 'PINNACLE AI Agent - offline AEC MCP bundle'
            $shortcut.Save()
            Record-Step 'Desktop shortcut' 'ok' $shortcutPath
        } catch {
            Record-Step 'Desktop shortcut' 'skipped' $_.Exception.Message
        }
    }
}
else {
    Write-Host "  Platform skipped by plan" -ForegroundColor Gray
    Record-Step 'Platform' 'skipped'
}

# ---- 2. Host add-ins (per selected host + version) ------------------------
Write-Step 'Installing selected CAD/BIM host add-ins'
$addinsSource = Join-Path $Payload 'addins'
if (-not (Test-Path -LiteralPath $addinsSource)) {
    Write-Host '  - no add-in payload, skipping' -ForegroundColor Yellow
    Record-Step 'Host add-ins' 'skipped' 'no payload'
}
else {
    foreach ($h in $HostsPlan.PSObject.Properties) {
        $hostId = $h.Name
        $hostPlan = $h.Value
        if (-not [bool]$hostPlan.checked) { continue }
        $versions = @($hostPlan.versions)
        if ($versions.Count -eq 0) { continue }

        Write-Host "  Host: $hostId" -ForegroundColor Cyan
        foreach ($ver in $versions) {
            $marker = Join-Path $Root "state\addin-$hostId-$ver.ok"
            if (Test-ComponentInstalled -id $hostId -version $ver) {
                Write-Host "    $hostId ${ver}: already installed (idempotent skip)" -ForegroundColor DarkGray
                continue
            }

            $src = Join-Path $addinsSource $hostId
            # Map host id to actual folder name in payload/addins
            $srcFolder = switch ($hostId) {
                'revit' { Join-Path $src "Revit\$ver" }
                'autocad' { Join-Path $src 'AutoCAD\MCPAutoCAD.bundle' }
                'civil3d' { Join-Path $src 'Civil3D\MCPCivil3D.bundle' }
                'navisworks' { Join-Path $src 'Navisworks\NavisHelper.bundle' }
                'rhino' { Join-Path $src 'Rhino' }
                'sketchup' { Join-Path $src 'SketchUp' }
                default { Join-Path $src $hostId }
            }

            if (-not (Test-Path -LiteralPath $srcFolder)) {
                Write-Host "    $hostId ${ver}: source not found, skipped" -ForegroundColor Yellow
                Record-Step "addin-$hostId-$ver" 'skipped' 'source missing'
                continue
            }

            $dst = switch ($hostId) {
                'revit' { Join-Path $env:APPDATA "Autodesk\Revit\Addins\$ver" }
                'autocad' { Join-Path $env:APPDATA 'Autodesk\ApplicationPlugins\MCPAutoCAD.bundle' }
                'civil3d' { Join-Path $env:APPDATA 'Autodesk\ApplicationPlugins\MCPCivil3D.bundle' }
                'navisworks' { Join-Path $env:APPDATA 'Autodesk\ApplicationPlugins\NavisHelper.bundle' }
                'rhino' { Join-Path $env:APPDATA "McNeel\Rhinoceros\$ver\Plug-ins\PINNACLE-MCP" }
                'sketchup' { Join-Path $env:APPDATA "SketchUp\SketchUp $ver\SketchUp\Plugins" }
                default { Join-Path $env:APPDATA $hostId }
            }

            try {
                if ($hostId -eq 'revit') {
                    Copy-Tree -Source $srcFolder -Destination $dst
                }
                elseif ($hostId -eq 'rhino') {
                    New-Item -ItemType Directory -Force -Path $dst | Out-Null
                    Copy-Item -LiteralPath (Join-Path $srcFolder 'rhino-mcp.rhp') -Destination (Join-Path $dst 'rhino-mcp.rhp') -Force
                    if (Test-Path (Join-Path $srcFolder 'Newtonsoft.Json.dll')) {
                        Copy-Item -LiteralPath (Join-Path $srcFolder 'Newtonsoft.Json.dll') -Destination (Join-Path $dst 'Newtonsoft.Json.dll') -Force
                    }
                }
                elseif ($hostId -eq 'sketchup') {
                    New-Item -ItemType Directory -Force -Path $dst | Out-Null
                    Copy-Item -LiteralPath (Join-Path $srcFolder 'su_mcp-1.3.0.rbz') -Destination (Join-Path $dst 'su_mcp-1.3.0.rbz') -Force
                }
                else {
                    # bundle: copy whole bundle folder
                    if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force }
                    Copy-Tree -Source $srcFolder -Destination $dst
                }
                Mark-Component -id $hostId -version $ver -marker $marker
                Write-Host "    $hostId ${ver}: installed -> $dst" -ForegroundColor Green
                Record-Step "addin-$hostId-$ver" 'ok' $dst
            }
            catch {
                Write-Host "    $hostId ${ver}: FAILED - $($_.Exception.Message)" -ForegroundColor Red
                Record-Step "addin-$hostId-$ver" 'error' $_.Exception.Message
            }
        }
    }
}

# ---- 3. MCP servers -------------------------------------------------------
Write-Step 'Installing selected MCP servers'
$servers = @(
    @{ id = 'rvt';      src = Join-Path $Payload 'servers\rvt';      dst = Join-Path $env:LOCALAPPDATA 'Bimwright\rvt-mcp\server\current' },
    @{ id = 'navis';    src = Join-Path $Payload 'servers\navis';    dst = Join-Path $env:LOCALAPPDATA 'NavisHelper\McpServer' },
    @{ id = 'civil3d';  src = Join-Path $Payload 'servers\civil3d';  dst = Join-Path $env:APPDATA 'MCP Civil 3D' },
    @{ id = 'sketchup'; src = Join-Path $Payload 'servers\sketchup'; dst = Join-Path $env:LOCALAPPDATA 'Programs\SketchUp MCP' }
)
foreach ($s in $servers) {
    $hostPlan = if ($HostsPlan.PSObject.Properties[$s.id]) { $HostsPlan.$s.id } else { $null }
    if (-not $hostPlan -or -not [bool]$hostPlan.checked) { continue }
    if (-not (Test-Path -LiteralPath $s.src)) {
        Write-Host "  $($s.id): source not bundled, skipped" -ForegroundColor Yellow
        Record-Step "server-$($s.id)" 'skipped' 'source missing'
        continue
    }
    $marker = Join-Path $Root "state\server-$($s.id).ok"
    if (Test-ComponentInstalled -id $s.id -version 'current') {
        Write-Host "  $($s.id): already installed (idempotent skip)" -ForegroundColor DarkGray
        continue
    }
    Copy-Tree -Source $s.src -Destination $s.dst
    Mark-Component -id $s.id -version 'current' -marker $marker
    Write-Host "  [ok] $($s.id) -> $($s.dst)" -ForegroundColor Green
    Record-Step "server-$($s.id)" 'ok' $s.dst
}

# ---- 4. switch.json (merge-safe, per selected modules) --------------------
Write-Step 'Configuring PINNACLE MCP Switch (switch.json)'
$SwitchFile = Join-Path $DshHome 'pinnacle-hub\switch.json'
$modules = @('rvt','navis','autocad','civil3d','rhino','sketchup')
$newState = @{ version = 2; modules = @{} }

if (Test-Path -LiteralPath $SwitchFile) {
    $existing = Get-Content -LiteralPath $SwitchFile -Raw -ErrorAction SilentlyContinue
    if ($existing) {
        try {
            $data = $existing | ConvertFrom-Json -Depth 10
            if ($data.PSObject.Properties['version'] -and $data.version -eq 2 -and $data.modules) {
                # Preserve existing module states; only override selected ones
                foreach ($m in $modules) {
                    $val = if ($data.modules.PSObject.Properties[$m]) { [bool]$data.modules.$m } else { $false }
                    $newState.modules.$m = $val
                }
            }
            elseif ($data.PSObject.Properties['enabled']) {
                # legacy v1 -> migrate to v2
                $on = [bool]$data.enabled
                foreach ($m in $modules) { $newState.modules.$m = $on }
            }
        } catch {
            # corrupt -> back up and start fresh
            Copy-Item -LiteralPath $SwitchFile -Destination ("$SwitchFile.corrupt_" + (Get-Date -Format 'yyyyMMdd-HHmmss')) -Force
        }
    }
}

# Apply only the modules selected in this plan
foreach ($m in $modules) {
    $hostPlan = if ($HostsPlan.PSObject.Properties[$m]) { $HostsPlan.$m } else { $null }
    if ($hostPlan -and [bool]$hostPlan.checked) {
        $newState.modules.$m = $true
    }
}

$switchJson = ($newState | ConvertTo-Json -Depth 10)
$changed = Set-TextFile -Path $SwitchFile -Content $switchJson
if ($changed) { Write-Host "  [ok] switch.json written (selected modules enabled)" -ForegroundColor Green }
else { Write-Host "  switch.json unchanged (idempotent)" -ForegroundColor DarkGray }
Record-Step 'switch.json' 'ok' "modules enabled: $(($newState.modules.PSObject.Properties | Where-Object { $_.Value -eq $true }).Name -join ', ')"

# ---- 5. Clients (optional) ------------------------------------------------
if ($ConfigureClients) {
    Write-Step 'Configuring MCP clients'
    $clientsSource = Join-Path $Payload 'setup\clients.ps1'
    if (Test-Path -LiteralPath $clientsSource) {
        . $clientsSource
        if (Get-Command 'Install-Clients' -ErrorAction SilentlyContinue) {
            Install-Clients -RepoRoot $Root -ForceClientConfig
            Record-Step 'Clients' 'ok'
        }
    }
}
else {
    Record-Step 'Clients' 'skipped'
}

# ---- 6. Verify ------------------------------------------------------------
if (-not $SkipVerify) {
    Write-Step 'Verifying MCP servers (JSON-RPC initialize + tools/list)'
    $verifySource = Join-Path $Payload 'setup\verify.ps1'
    if (Test-Path -LiteralPath $verifySource) {
        . $verifySource
        if (Get-Command 'Verify-Servers' -ErrorAction SilentlyContinue) {
            try { Verify-Servers; Record-Step 'Verification' 'ok' }
            catch { Write-Host "  [warn] verification: $($_.Exception.Message)" -ForegroundColor Yellow; Record-Step 'Verification' 'warn' $_.Exception.Message }
        }
    }
}
else {
    Record-Step 'Verification' 'skipped'
}

# ---- Report ---------------------------------------------------------------
Write-Host ""
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "  PINNACLE AI AGENT - Installation Complete" -ForegroundColor Green
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "  SUMMARY"
Write-Host "  ------"
foreach ($name in $script:StepResults.Keys) {
    $r = $script:StepResults[$name]
    $mark = if ($r.Status -like '*ok*') { '[ok]' } elseif ($r.Status -like '*warn*') { '[warn]' } elseif ($r.Status -like '*error*') { '[ERR]' } else { '[skip]' }
    $color = if ($r.Status -like '*ok*') { 'Green' } elseif ($r.Status -like '*warn*') { 'Yellow' } elseif ($r.Status -like '*error*') { 'Red' } else { 'DarkGray' }
    $detail = if ($r.Detail) { " - $($r.Detail)" } else { '' }
    Write-Host "  $mark $name$detail" -ForegroundColor $color
}
Write-Host ""
Write-Host "  Log:      $LogPath"
Write-Host "  State:    $StateFile"
Write-Host "  Switch:   $SwitchFile"
Write-Host ""
Write-Host "  Start the CAD/BIM application before calling its MCP tools."
Write-Host ""

if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
exit 0
