<#
.SYNOPSIS
    Universal, portable Windows storage analyzer and reclaimer.
.DESCRIPTION
    Scans and reclaims disk space across System/OS, User Files, Virtualization/WSL/Docker,
    Local AI/ML weights, and Developer/Browser caches.
    Compatible with Windows 10, Windows 11, and Windows Server (PowerShell 5.1 & PowerShell 7+).
.PARAMETER Analyze
    Runs a fast, read-only diagnostic scan of all storage hotspots (Default mode).
.PARAMETER Clean
    Displays the full storage analysis first, then launches the interactive cleanup wizard.
.PARAMETER Category
    Restricts scan or cleanup to a specific category: 'All', 'System', 'User', 'Virtualization', 'AI', 'Dev'.
.PARAMETER Detailed
    Shows granular file-by-file and subfolder listings during analysis.
.PARAMETER AutoConfirm
    Skips interactive confirmation prompts during cleanup (useful for automated jobs).
.EXAMPLE
    .\Manage-Storage.ps1
    Runs default comprehensive storage analysis.
.EXAMPLE
    .\Manage-Storage.ps1 -Clean
    Shows the storage analysis first, then prompts interactively for cleanups.
.EXAMPLE
    .\Manage-Storage.ps1 -Clean -Category AI
    Prompts to clean only local AI models and caches.
#>

[CmdletBinding(DefaultParameterSetName = 'Analyze')]
param(
    [Parameter(ParameterSetName = 'Analyze')]
    [switch]$Analyze,

    [Parameter(ParameterSetName = 'Clean')]
    [switch]$Clean,

    [ValidateSet('All', 'System', 'User', 'Virtualization', 'AI', 'Dev')]
    [string]$Category = 'All',

    [switch]$Detailed,
    [switch]$AutoConfirm,
    [Parameter(ValueFromPipeline = $true)]
    [psobject]$PipelineInput
)

$ErrorActionPreference = 'SilentlyContinue'

# ==============================================================================
# Helper Functions
# ==============================================================================

function Format-Size([double]$bytes) {
    if ($bytes -ge 1GB) {
        return "$([math]::Round($bytes / 1GB, 2)) GB"
    } elseif ($bytes -ge 1MB) {
        return "$([math]::Round($bytes / 1MB, 2)) MB"
    } elseif ($bytes -ge 1KB) {
        return "$([math]::Round($bytes / 1KB, 2)) KB"
    } else {
        return "$bytes B"
    }
}

function Get-FolderSizeFast([string]$folderPath) {
    if (-not (Test-Path -LiteralPath $folderPath)) { return 0 }
    $res = robocopy $folderPath "C:\Null" /L /E /BYTES /NFL /NDL /NJH /R:0 /W:0 /XJ /MT:16
    if (($res | Out-String) -match 'Bytes\s*:\s*(\d+)') {
        return [double]$matches[1]
    }
    return 0
}

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]$identity
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Prompt-Confirm([string]$message, [string]$default = "N") {
    if ($AutoConfirm) { return $true }
    $promptText = if ($default -eq "Y") { "[Y/n] (Default: Y)" } else { "[y/N] (Default: N)" }
    Write-Host "$message $promptText : " -ForegroundColor Yellow -NoNewline
    $response = Read-Host
    if ([string]::IsNullOrWhiteSpace($response)) {
        return ($default -eq "Y")
    }
    return ($response -match '^[Yy]')
}

# ==============================================================================
# Environment Paths (Dynamic & Fully Portable)
# ==============================================================================
$SystemDrive = $env:SystemDrive
if (-not $SystemDrive) { $SystemDrive = "C:" }

$UserProfile   = $env:USERPROFILE
$LocalAppData  = $env:LOCALAPPDATA
$AppData       = $env:APPDATA
$SystemRoot    = $env:SystemRoot
if (-not $SystemRoot) { $SystemRoot = "C:\Windows" }
$TempDir       = $env:TEMP

# ==============================================================================
# Mode: ANALYZE
# ==============================================================================
function Invoke-AnalyzeMode {
    Write-Host "`n========================================================" -ForegroundColor Cyan
    Write-Host "       WINDOWS STORAGE ANALYSIS REPORT                 " -ForegroundColor Cyan
    Write-Host "========================================================`n" -ForegroundColor Cyan

    # 1. Drive Overview
    $drive = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$SystemDrive'"
    if ($drive) {
        $totalGB = [math]::Round($drive.Size / 1GB, 2)
        $freeGB  = [math]::Round($drive.FreeSpace / 1GB, 2)
        $usedGB  = [math]::Round(($drive.Size - $drive.FreeSpace) / 1GB, 2)
        $freePct = [math]::Round(($drive.FreeSpace / $drive.Size) * 100, 1)

        Write-Host "--- Drive Capacity ($SystemDrive) ---" -ForegroundColor White
        Write-Host "Total Size: $totalGB GB | Used: $usedGB GB | Free: $freeGB GB ($freePct%)" -ForegroundColor $(if ($freePct -lt 15) { 'Red' } else { 'Green' })
        if ($freePct -lt 15) {
            Write-Host "WARNING: Drive free space is critically low (<15%)." -ForegroundColor Red
        }
    }

    $grandSummary = @()

    # --- CATEGORY 1: SYSTEM & OS ---
    if ($Category -in @('All', 'System')) {
        Write-Host "`n[1] SYSTEM & WINDOWS CORE" -ForegroundColor Yellow

        # Root files
        $pagefile = Get-Item "$SystemDrive\pagefile.sys" -Force -ErrorAction SilentlyContinue
        $hiberfil = Get-Item "$SystemDrive\hiberfil.sys" -Force -ErrorAction SilentlyContinue
        $swapfile = Get-Item "$SystemDrive\swapfile.sys" -Force -ErrorAction SilentlyContinue

        if ($pagefile) {
            $grandSummary += [PSCustomObject]@{ Category = 'System'; Item = 'pagefile.sys (Virtual Memory)'; Bytes = $pagefile.Length; Size = Format-Size $pagefile.Length; IsBaseline = $false }
            Write-Host "  * pagefile.sys (Paging File): $(Format-Size $pagefile.Length)"
        }
        if ($hiberfil) {
            $grandSummary += [PSCustomObject]@{ Category = 'System'; Item = 'hiberfil.sys (Hibernation)'; Bytes = $hiberfil.Length; Size = Format-Size $hiberfil.Length; IsBaseline = $false }
            Write-Host "  * hiberfil.sys (Hibernation): $(Format-Size $hiberfil.Length)"
        }
        if ($swapfile) {
            $grandSummary += [PSCustomObject]@{ Category = 'System'; Item = 'swapfile.sys (UWP Swap)'; Bytes = $swapfile.Length; Size = Format-Size $swapfile.Length; IsBaseline = $false }
            Write-Host "  * swapfile.sys (Swap File):   $(Format-Size $swapfile.Length)"
        }

        # WinSxS
        $winsxsSize = Get-FolderSizeFast "$SystemRoot\WinSxS"
        if ($winsxsSize -gt 0) {
            $isBaseline = ($winsxsSize -le 13.5GB)
            $label = if ($isBaseline) {
                "Windows Component Store (WinSxS) [Clean - Active OS Baseline]"
            } else {
                "Windows Component Store (WinSxS) [Reclaimable via DISM]"
            }
            $grandSummary += [PSCustomObject]@{
                Category = 'System'
                Item = $label
                Bytes = $winsxsSize
                Size = Format-Size $winsxsSize
                IsBaseline = $isBaseline
            }
            Write-Host "  * WinSxS (Component Store):   $(Format-Size $winsxsSize) $(if ($isBaseline) { '(Clean: Active OS Baseline is 10-13 GB)' } else { '(Reclaimable via DISM)' })" -ForegroundColor $(if ($isBaseline) { 'Green' } else { 'Yellow' })
        }

        # SoftwareDistribution Download
        $swDistSize = Get-FolderSizeFast "$SystemRoot\SoftwareDistribution\Download"
        if ($swDistSize -gt 50MB) {
            $grandSummary += [PSCustomObject]@{ Category = 'System'; Item = 'Windows Update Download Cache'; Bytes = $swDistSize; Size = Format-Size $swDistSize; IsBaseline = $false }
            Write-Host "  * Windows Update Cache:       $(Format-Size $swDistSize)"
        }

        # Crash Dumps
        $crashBytes = 0
        $memDmp = Get-Item "$SystemRoot\MEMORY.DMP" -Force -ErrorAction SilentlyContinue
        if ($memDmp) { $crashBytes += $memDmp.Length }
        $minidumps = Get-ChildItem "$SystemRoot\Minidump" -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum
        if ($minidumps.Sum) { $crashBytes += $minidumps.Sum }
        $appCrash = Get-ChildItem "$LocalAppData\CrashDumps" -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum
        if ($appCrash.Sum) { $crashBytes += $appCrash.Sum }

        if ($crashBytes -gt 10MB) {
            $grandSummary += [PSCustomObject]@{ Category = 'System'; Item = 'Memory & Crash Dumps'; Bytes = $crashBytes; Size = Format-Size $crashBytes; IsBaseline = $false }
            Write-Host "  * Memory & Crash Dumps:       $(Format-Size $crashBytes)"
        }

        # Recycle Bin
        $recycleSize = Get-FolderSizeFast "$SystemDrive\`$Recycle.Bin"
        if ($recycleSize -gt 50MB) {
            $grandSummary += [PSCustomObject]@{ Category = 'System'; Item = 'Recycle Bin'; Bytes = $recycleSize; Size = Format-Size $recycleSize; IsBaseline = $false }
            Write-Host "  * Recycle Bin:                $(Format-Size $recycleSize)"
        }
    }

    # --- CATEGORY 2: USER FILES & DUPLICATES ---
    if ($Category -in @('All', 'User')) {
        Write-Host "`n[2] USER FILES, ARCHIVES & DUPLICATES" -ForegroundColor Yellow

        # Large files on Desktop & Downloads (> 500MB)
        $largeFiles = @()
        foreach ($folder in @("$UserProfile\Desktop", "$UserProfile\Downloads")) {
            if (Test-Path $folder) {
                Get-ChildItem -Path $folder -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Length -ge 500MB } | ForEach-Object {
                    $largeFiles += $_
                }
            }
        }
        if ($largeFiles.Count -gt 0) {
            Write-Host "  * Large Files (>500MB) in Desktop/Downloads:" -ForegroundColor Cyan
            foreach ($lf in $largeFiles) {
                Write-Host "    - $($lf.Name) ($(Format-Size $lf.Length)) in $(Split-Path $lf.FullName -Leaf -Resolve:$false)"
                $grandSummary += [PSCustomObject]@{ Category = 'User'; Item = "Large File: $($lf.Name)"; Bytes = $lf.Length; Size = Format-Size $lf.Length; IsBaseline = $false }
            }
        } else {
            Write-Host "  * No single files > 500 MB in Desktop or Downloads."
        }

        # Duplicate download detection (e.g. * (1).ext)
        $duplicates = @()
        if (Test-Path "$UserProfile\Downloads") {
            Get-ChildItem -Path "$UserProfile\Downloads" -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '\s\(\d+\)\.[a-zA-Z0-9]+$' } | ForEach-Object {
                $baseName = $_.Name -replace '\s\(\d+\)(\.[a-zA-Z0-9]+$)', '$1'
                $basePath = Join-Path $_.DirectoryName $baseName
                if (Test-Path $basePath) {
                    $duplicates += $_
                }
            }
        }
        if ($duplicates.Count -gt 0) {
            Write-Host "  * Potential Duplicate Downloads Found:" -ForegroundColor Cyan
            $dupTotalBytes = 0
            foreach ($dup in $duplicates) {
                $dupTotalBytes += $dup.Length
                Write-Host "    - $($dup.Name) ($(Format-Size $dup.Length))"
            }
            $grandSummary += [PSCustomObject]@{ Category = 'User'; Item = "Duplicate Downloads ($($duplicates.Count) files)"; Bytes = $dupTotalBytes; Size = Format-Size $dupTotalBytes; IsBaseline = $false }
        }

        # Temp directory
        $tempSize = Get-FolderSizeFast $TempDir
        if ($tempSize -gt 50MB) {
            $grandSummary += [PSCustomObject]@{ Category = 'User'; Item = 'User Temp Directory (%TEMP%)'; Bytes = $tempSize; Size = Format-Size $tempSize; IsBaseline = $false }
            Write-Host "  * User Temp Folder:           $(Format-Size $tempSize)"
        }
    }

    # --- CATEGORY 3: VIRTUALIZATION & CONTAINERS ---
    if ($Category -in @('All', 'Virtualization')) {
        Write-Host "`n[3] VIRTUALIZATION & CONTAINERS" -ForegroundColor Yellow

        # Docker VHDX
        $dockerVhdPath = "$LocalAppData\Docker\wsl\disk\docker_data.vhdx"
        if (Test-Path $dockerVhdPath) {
            $dVhd = Get-Item $dockerVhdPath
            $grandSummary += [PSCustomObject]@{ Category = 'Virtualization'; Item = 'Docker WSL Disk (docker_data.vhdx)'; Bytes = $dVhd.Length; Size = Format-Size $dVhd.Length; IsBaseline = $false }
            Write-Host "  * Docker Data VHDX:           $(Format-Size $dVhd.Length)"
        }

        # WSL Distros
        if (Get-Command wsl -ErrorAction SilentlyContinue) {
            $wslOutput = wsl -l -v 2>$null
            if ($wslOutput) {
                Write-Host "  * Registered WSL Distributions:" -ForegroundColor Cyan
                $wslOutput | ForEach-Object { if ($_ -match '\S') { Write-Host "    $_" } }
            }
        }
    }

    # --- CATEGORY 4: LOCAL AI & MACHINE LEARNING ---
    if ($Category -in @('All', 'AI')) {
        Write-Host "`n[4] LOCAL AI & MACHINE LEARNING" -ForegroundColor Yellow

        # Ollama Models
        $ollamaManifests = "$UserProfile\.ollama\models\manifests"
        $ollamaBlobs     = "$UserProfile\.ollama\models\blobs"
        if (Test-Path $ollamaBlobs) {
            $ollamaSize = Get-FolderSizeFast "$UserProfile\.ollama\models"
            if ($ollamaSize -gt 10MB) {
                $grandSummary += [PSCustomObject]@{ Category = 'AI'; Item = 'Ollama Model Weights'; Bytes = $ollamaSize; Size = Format-Size $ollamaSize; IsBaseline = $false }
                Write-Host "  * Ollama Models Total Size:   $(Format-Size $ollamaSize)"
                if (Test-Path $ollamaManifests) {
                    $models = Get-ChildItem -Path $ollamaManifests -Recurse -File
                    foreach ($m in $models) {
                        $modelTag = $m.FullName.Replace($ollamaManifests, '').TrimStart('\').Replace('\', ':')
                        Write-Host "    - Model tag: $modelTag"
                    }
                }
            }
        } else {
            Write-Host "  * No Ollama models found."
        }

        # HuggingFace Cache
        $hfHub = "$UserProfile\.cache\huggingface\hub"
        if (Test-Path $hfHub) {
            $hfSize = Get-FolderSizeFast $hfHub
            if ($hfSize -gt 50MB) {
                $grandSummary += [PSCustomObject]@{ Category = 'AI'; Item = 'HuggingFace Hub Cache'; Bytes = $hfSize; Size = Format-Size $hfSize; IsBaseline = $false }
                Write-Host "  * HuggingFace Models Cache:   $(Format-Size $hfSize)"
            }
        }

        # PyTorch Cache
        $torchCache = "$UserProfile\.cache\torch"
        if (Test-Path $torchCache) {
            $torchSize = Get-FolderSizeFast $torchCache
            if ($torchSize -gt 50MB) {
                $grandSummary += [PSCustomObject]@{ Category = 'AI'; Item = 'PyTorch Cache'; Bytes = $torchSize; Size = Format-Size $torchSize; IsBaseline = $false }
                Write-Host "  * PyTorch Cache:              $(Format-Size $torchSize)"
            }
        }
    }

    # --- CATEGORY 5: DEVELOPER & BROWSER CACHES ---
    if ($Category -in @('All', 'Dev')) {
        Write-Host "`n[5] DEVELOPER & BROWSER CACHES" -ForegroundColor Yellow

        $devCaches = @(
            @{ Name = 'Python Pip Cache'; Path = "$LocalAppData\pip\cache" },
            @{ Name = 'NPM Cache'; Path = "$AppData\npm-cache" },
            @{ Name = 'Yarn Cache'; Path = "$LocalAppData\Yarn\Cache" },
            @{ Name = '.NET NuGet Packages'; Path = "$UserProfile\.nuget\packages" },
            @{ Name = 'Rust Cargo Registry Cache'; Path = "$UserProfile\.cargo\registry\cache" },
            @{ Name = 'Google Chrome Cache'; Path = "$LocalAppData\Google\Chrome\User Data\Default\Cache" },
            @{ Name = 'Microsoft Edge Cache'; Path = "$LocalAppData\Microsoft\Edge\User Data\Default\Cache" },
            @{ Name = 'Brave Browser Cache'; Path = "$LocalAppData\BraveSoftware\Brave-Browser\User Data\Default\Cache" },
            @{ Name = 'Discord Cache'; Path = "$AppData\discord\Cache" },
            @{ Name = 'Slack Cache'; Path = "$AppData\Slack\Cache" }
        )

        foreach ($dc in $devCaches) {
            if (Test-Path $dc.Path) {
                $sz = Get-FolderSizeFast $dc.Path
                if ($sz -gt 50MB) {
                    $grandSummary += [PSCustomObject]@{ Category = 'Dev'; Item = $dc.Name; Bytes = $sz; Size = Format-Size $sz; IsBaseline = $false }
                    Write-Host "  * $($dc.Name): $(Format-Size $sz)"
                }
            }
        }
    }

    # Summary Table
    Write-Host "`n========================================================" -ForegroundColor Cyan
    Write-Host "       TOP STORAGE CONSUMERS & RECLAIM TARGETS          " -ForegroundColor Cyan
    Write-Host "========================================================" -ForegroundColor Cyan

    if ($grandSummary.Count -gt 0) {
        $grandSummary | Sort-Object Bytes -Descending | Format-Table Category, Item, Size -AutoSize
        $reclaimableItems = $grandSummary | Where-Object { -not $_.IsBaseline }
        $totalReclaimableBytes = ($reclaimableItems | Measure-Object -Property Bytes -Sum).Sum
        Write-Host "Actionable / Reclaimable Storage Identified: $(Format-Size $totalReclaimableBytes)" -ForegroundColor Green
        if ($grandSummary | Where-Object { $_.IsBaseline }) {
            Write-Host "(Note: Essential OS baselines such as active WinSxS are excluded from actionable total.)" -ForegroundColor DarkGray
        }
    } else {
        Write-Host "No major storage hogs detected in selected categories." -ForegroundColor Green
    }
}

# ==============================================================================
# Mode: CLEAN
# ==============================================================================
function Invoke-CleanMode {
    # 1. ALWAYS run the analysis first so the user sees current space allocation!
    Invoke-AnalyzeMode

    Write-Host "`n========================================================" -ForegroundColor Magenta
    Write-Host "       INTERACTIVE STORAGE RECLAIM WIZARD              " -ForegroundColor Magenta
    Write-Host "========================================================" -ForegroundColor Magenta

    if (-not (Prompt-Confirm "`nWould you like to proceed with the interactive cleanup wizard?")) {
        Write-Host "Cleanup aborted. No files or settings were changed.`n" -ForegroundColor DarkGray
        return
    }

    $isAdmin = Test-IsAdmin
    if (-not $isAdmin) {
        Write-Host "`n[NOTE] Running in standard user mode. System-level cleanups (DISM / WinSxS) require Administrator rights.`n" -ForegroundColor Yellow
    }

    $totalReclaimedBytes = 0

    # 1. QUICK WINS: User Temp & Duplicate Files
    if ($Category -in @('All', 'User')) {
        Write-Host "`n--- [Step 1] User Temp & Downloads Cleanup ---" -ForegroundColor Cyan

        # Temp directory
        if (Prompt-Confirm "Clean unpinned User Temporary Files older than 24 hours in %TEMP%?") {
            $tempFiles = Get-ChildItem -Path $TempDir -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer -and $_.LastWriteTime -lt (Get-Date).AddDays(-1) }
            $tempBytes = 0
            foreach ($tf in $tempFiles) {
                $tempBytes += $tf.Length
                Remove-Item -LiteralPath $tf.FullName -Force -ErrorAction SilentlyContinue
            }
            Write-Host "Cleaned $(Format-Size $tempBytes) from user Temp folder." -ForegroundColor Green
            $totalReclaimedBytes += $tempBytes
        }

        # Duplicate downloads
        $duplicates = @()
        if (Test-Path "$UserProfile\Downloads") {
            Get-ChildItem -Path "$UserProfile\Downloads" -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '\s\(\d+\)\.[a-zA-Z0-9]+$' } | ForEach-Object {
                $baseName = $_.Name -replace '\s\(\d+\)(\.[a-zA-Z0-9]+$)', '$1'
                $basePath = Join-Path $_.DirectoryName $baseName
                if (Test-Path $basePath) {
                    $duplicates += $_
                }
            }
        }
        if ($duplicates.Count -gt 0) {
            Write-Host "Found $($duplicates.Count) duplicate download files." -ForegroundColor Yellow
            if (Prompt-Confirm "Delete these duplicate downloads?") {
                $dupBytes = 0
                foreach ($dup in $duplicates) {
                    $dupBytes += $dup.Length
                    Remove-Item -LiteralPath $dup.FullName -Force -ErrorAction SilentlyContinue
                    Write-Host "  Deleted: $($dup.Name)"
                }
                Write-Host "Cleaned $(Format-Size $dupBytes) from duplicate downloads." -ForegroundColor Green
                $totalReclaimedBytes += $dupBytes
            }
        }
    }

    # 2. QUICK WINS: Developer & Browser Caches
    if ($Category -in @('All', 'Dev')) {
        Write-Host "`n--- [Step 2] Developer & Browser Caches ---" -ForegroundColor Cyan

        $devCaches = @(
            @{ Name = 'Python Pip Cache'; Path = "$LocalAppData\pip\cache" },
            @{ Name = 'NPM Cache'; Path = "$AppData\npm-cache" },
            @{ Name = 'Yarn Cache'; Path = "$LocalAppData\Yarn\Cache" },
            @{ Name = 'Google Chrome Cache'; Path = "$LocalAppData\Google\Chrome\User Data\Default\Cache" },
            @{ Name = 'Microsoft Edge Cache'; Path = "$LocalAppData\Microsoft\Edge\User Data\Default\Cache" },
            @{ Name = 'Brave Browser Cache'; Path = "$LocalAppData\BraveSoftware\Brave-Browser\User Data\Default\Cache" },
            @{ Name = 'Discord Cache'; Path = "$AppData\discord\Cache" },
            @{ Name = 'Slack Cache'; Path = "$AppData\Slack\Cache" }
        )

        foreach ($dc in $devCaches) {
            if (Test-Path $dc.Path) {
                $sz = Get-FolderSizeFast $dc.Path
                if ($sz -gt 50MB) {
                    if (Prompt-Confirm "Purge $($dc.Name) ($(Format-Size $sz))?") {
                        Remove-Item -LiteralPath "$($dc.Path)\*" -Recurse -Force -ErrorAction SilentlyContinue
                        Write-Host "Cleaned $($dc.Name) (+$(Format-Size $sz))." -ForegroundColor Green
                        $totalReclaimedBytes += $sz
                    }
                }
            }
        }
    }

    # 3. Local AI & Machine Learning Cleanup
    if ($Category -in @('All', 'AI')) {
        Write-Host "`n--- [Step 3] Local AI & Machine Learning Models ---" -ForegroundColor Cyan

        $ollamaDir = "$UserProfile\.ollama\models"
        if (Test-Path $ollamaDir) {
            $sz = Get-FolderSizeFast $ollamaDir
            if ($sz -gt 10MB) {
                Write-Host "Ollama models detected: $(Format-Size $sz)" -ForegroundColor Yellow
                if (Prompt-Confirm "Delete all local Ollama model weights to reclaim $(Format-Size $sz)?") {
                    Remove-Item -LiteralPath $ollamaDir -Recurse -Force -ErrorAction SilentlyContinue
                    Write-Host "Deleted Ollama models (+$(Format-Size $sz))." -ForegroundColor Green
                    $totalReclaimedBytes += $sz
                }
            }
        }

        $hfHub = "$UserProfile\.cache\huggingface\hub"
        if (Test-Path $hfHub) {
            $sz = Get-FolderSizeFast $hfHub
            if ($sz -gt 50MB) {
                Write-Host "HuggingFace cache detected: $(Format-Size $sz)" -ForegroundColor Yellow
                if (Prompt-Confirm "Delete HuggingFace model cache?") {
                    Remove-Item -LiteralPath $hfHub -Recurse -Force -ErrorAction SilentlyContinue
                    Write-Host "Deleted HuggingFace cache (+$(Format-Size $sz))." -ForegroundColor Green
                    $totalReclaimedBytes += $sz
                }
            }
        }
    }

    # 4. Virtualization & Docker Cleanup
    if ($Category -in @('All', 'Virtualization')) {
        Write-Host "`n--- [Step 4] Virtualization & Docker Cleanup ---" -ForegroundColor Cyan

        $dockerVhdPath = "$LocalAppData\Docker\wsl\disk\docker_data.vhdx"
        if (Test-Path $dockerVhdPath) {
            $sz = (Get-Item $dockerVhdPath).Length
            Write-Host "Docker virtual disk detected: $(Format-Size $sz)" -ForegroundColor Yellow
            if (Prompt-Confirm "Shut down WSL and delete unused docker_data.vhdx?") {
                if (Get-Command wsl -ErrorAction SilentlyContinue) { wsl --shutdown }
                Remove-Item -LiteralPath $dockerVhdPath -Force -ErrorAction SilentlyContinue
                Write-Host "Deleted Docker virtual disk (+$(Format-Size $sz))." -ForegroundColor Green
                $totalReclaimedBytes += $sz
            }
        }

        if (Get-Command wsl -ErrorAction SilentlyContinue) {
            if (Prompt-Confirm "Compact active WSL 2 distributions to shrink dynamic disks?") {
                wsl --shutdown
                $distros = wsl -l -q 2>$null | Where-Object { $_ -match '\S' }
                foreach ($d in $distros) {
                    $dClean = $d.Trim()
                    Write-Host "Compacting WSL distro '$dClean'..." -ForegroundColor White
                    wsl --manage $dClean --compact 2>$null
                }
                Write-Host "WSL compaction complete." -ForegroundColor Green
            }
        }
    }

    # 5. System Cleanup (Elevated - Placed at end as it takes several minutes)
    if ($Category -in @('All', 'System')) {
        Write-Host "`n--- [Step 5] System & Windows Component Cleanup ---" -ForegroundColor Cyan
        if ($isAdmin) {
            if (Prompt-Confirm "Empty Recycle Bin for all users?") {
                Clear-RecycleBin -Force -ErrorAction SilentlyContinue
                Write-Host "Emptied Recycle Bin." -ForegroundColor Green
            }
            if (Prompt-Confirm "Clean Windows Update Download Cache (SoftwareDistribution\Download)?") {
                $swPath = "$SystemRoot\SoftwareDistribution\Download"
                $sz = Get-FolderSizeFast $swPath
                Remove-Item -Path "$swPath\*" -Recurse -Force -ErrorAction SilentlyContinue
                Write-Host "Cleaned Windows Update cache (+$(Format-Size $sz))." -ForegroundColor Green
                $totalReclaimedBytes += $sz
            }
            Write-Host "[NOTE: DISM is a deep system cleanup that compresses obsolete updates and can take 5-15 minutes.]" -ForegroundColor DarkYellow
            if (Prompt-Confirm "Run DISM Component Store Cleanup (Dism /StartComponentCleanup /ResetBase)?") {
                Write-Host "Starting DISM Component Cleanup (please wait, this may take several minutes)..." -ForegroundColor White
                & dism.exe /Online /Cleanup-Image /StartComponentCleanup /ResetBase
            }
        } else {
            Write-Host "Skipping DISM and System Update cleanup (requires elevated Administrator PowerShell session)." -ForegroundColor DarkGray
            Write-Host "To run system cleanup, launch PowerShell as Administrator and run:" -ForegroundColor DarkGray
            Write-Host "  Dism.exe /Online /Cleanup-Image /StartComponentCleanup /ResetBase`n" -ForegroundColor DarkCyan
        }
    }

    # Summary
    Write-Host "`n========================================================" -ForegroundColor Magenta
    Write-Host "             CLEANUP SUMMARY                           " -ForegroundColor Magenta
    Write-Host "========================================================" -ForegroundColor Magenta
    Write-Host "Total Disk Space Reclaimed: $(Format-Size $totalReclaimedBytes)" -ForegroundColor Green

    # Show new free space
    $drive = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$SystemDrive'"
    if ($drive) {
        $freeGB  = [math]::Round($drive.FreeSpace / 1GB, 2)
        $freePct = [math]::Round(($drive.FreeSpace / $drive.Size) * 100, 1)
        Write-Host "Updated Drive Free Space:   $freeGB GB ($freePct% free)`n" -ForegroundColor Green
    }
}

# ==============================================================================
# Entry Point Routing
# ==============================================================================
if ($Clean) {
    Invoke-CleanMode
} else {
    Invoke-AnalyzeMode
}


