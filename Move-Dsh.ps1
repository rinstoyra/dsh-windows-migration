[CmdletBinding()]
param(
    [ValidateSet('Backup', 'Restore', 'Verify')][string]$Mode,
    [string]$Package,
    [string]$DataRoot,
    [string]$WorkspaceBase,
    [switch]$Interactive
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Normalize-Path([string]$Value) {
    if ($Value -notmatch '^[A-Za-z]:[\\/]') { throw 'Use an absolute local Windows drive path.' }
    $full = [IO.Path]::GetFullPath($Value)
    if ($full -eq [IO.Path]::GetPathRoot($full)) { return $full }
    return $full.TrimEnd('\')
}

function In-Tree([string]$Path, [string]$Root) {
    return $Path.Equals($Root, [StringComparison]::OrdinalIgnoreCase) -or
        $Path.StartsWith($Root.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Get-Relative([string]$Path, [string]$Root) {
    if (!(In-Tree $Path $Root)) { throw 'Path is outside its declared root.' }
    return $Path.Substring($Root.Length).TrimStart('\')
}

function Join-Relative([string]$Root, [string]$Relative) {
    if (!$Relative) { return $Root }
    if ([IO.Path]::IsPathRooted($Relative) -or $Relative -match ':|(^|[\\/])\.\.?([\\/]|$)') {
        throw 'Invalid relative path in migration manifest.'
    }
    return Normalize-Path ([IO.Path]::Combine($Root, $Relative))
}

function Assert-PlainAncestors([string]$Path) {
    if (Test-NetworkDrive $Path) { throw 'Use a local drive for Windows migration.' }
    for ($cursor = $Path; $cursor; $cursor = [IO.Path]::GetDirectoryName($cursor)) {
        $item = Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue
        if ($null -ne $item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Resolve the linked path to its actual local folder before continuing: $cursor"
        }
    }
}

function Write-Json([string]$Path, $Value) {
    [IO.File]::WriteAllText($Path, (ConvertTo-Json -InputObject $Value -Depth 12), [Text.UTF8Encoding]::new($false))
}

function Read-Json([string]$Path) {
    return ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8))
}

function Get-DshDataRoot {
    if ($DataRoot) { return Normalize-Path $DataRoot }
    $desktopHome = Join-Path $env:APPDATA 'DSH NEXT\home'
    $selected = Join-Path $desktopHome 'desktop-next-location.json'
    $last = Join-Path $desktopHome 'desktop-next-last-home.json'
    if ([IO.File]::Exists($selected)) { return Normalize-Path ((Read-Json $selected).home) }
    if ($env:DSH_DESKTOP_NEXT_HOME) { return Normalize-Path $env:DSH_DESKTOP_NEXT_HOME }
    if ($env:DSH_HOME) { return Normalize-Path $env:DSH_HOME }
    if ([IO.File]::Exists($last)) { return Normalize-Path ((Read-Json $last).home) }
    return Normalize-Path (Join-Path $env:USERPROFILE '.dsh')
}

function Test-NetworkDrive([string]$Path) {
    return [IO.DriveInfo]::new([IO.Path]::GetPathRoot($Path)).DriveType -eq [IO.DriveType]::Network
}

function Get-WorkspacePath([string]$Path) {
    if ($Path -notmatch '^[A-Za-z]:[\\/]') { return $Path }
    return Normalize-Path $Path
}

function Get-BackupWorkspaces([string]$Source, $Index) {
    if ($null -eq $Index) { return }
    $paths = $Index.tables.workspaces.PSObject.Properties | ForEach-Object {
        Get-WorkspacePath $_.Value.path
    } | Select-Object -Unique | Sort-Object Length
    foreach ($path in $paths) {
        $availability = if ($path -notmatch '^[A-Za-z]:[\\/]' -or (Test-NetworkDrive $path) -or
            $path -eq [IO.Path]::GetPathRoot($path) -or
            ($path -ne $Source -and (In-Tree $Source $path))) { 'Unsupported' }
        elseif (![IO.Directory]::Exists($path)) { 'Missing' }
        elseif ($path -eq $Source) { 'IncludedInHome' }
        else {
            try { Assert-PlainAncestors $path; 'Selectable' } catch { 'Unsupported' }
        }
        [pscustomobject]@{ Path=$path; Availability=$availability }
    }
}

function Select-BackupWorkspaces($Workspaces) {
    $choices = @($Workspaces | Where-Object Availability -eq 'Selectable')
    if (!$choices.Count) {
        Write-Host 'No selectable workspaces. The backup will include DSH data.'
        return @{ Paths=@() }
    }
    Add-Type -AssemblyName System.Windows.Forms
    $form = [Windows.Forms.Form]::new()
    $form.Text = 'DSH Migration - Select workspaces'
    $form.Width = 780
    $form.Height = 450
    $form.StartPosition = 'CenterScreen'
    $form.MinimizeBox = $false
    $heading = [Windows.Forms.Label]::new()
    $heading.Text = "Select entire workspaces to migrate. DSH data is always included. Unavailable: $(@($Workspaces | Where-Object Availability -in 'Missing','Unsupported').Count)."
    $heading.Height = 42
    $heading.Dock = 'Top'
    $heading.Padding = [Windows.Forms.Padding]::new(8)
    $list = [Windows.Forms.CheckedListBox]::new()
    $list.CheckOnClick = $true
    $list.HorizontalScrollbar = $true
    $list.Dock = 'Fill'
    foreach ($choice in $choices) { [void]$list.Items.Add($choice.Path, $true) }
    $buttons = [Windows.Forms.FlowLayoutPanel]::new()
    $buttons.Dock = 'Bottom'
    $buttons.Height = 42
    $buttons.FlowDirection = 'RightToLeft'
    foreach ($button in @(@{Text='Continue'; Result='OK'}, @{Text='Cancel'; Result='Cancel'})) {
        $control = [Windows.Forms.Button]::new()
        $control.Text = $button.Text
        $control.DialogResult = $button.Result
        $buttons.Controls.Add($control)
        if ($button.Result -eq 'OK') { $form.AcceptButton = $control } else { $form.CancelButton = $control }
    }
    $form.Controls.Add($list)
    $form.Controls.Add($heading)
    $form.Controls.Add($buttons)
    try {
        if ($form.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return }
        return @{ Paths=@(foreach ($path in $list.CheckedItems) { $path }) }
    } finally { $form.Dispose() }
}

function Write-OperationLog($Log, [string]$Event) {
    if (!$Log -or !$Log.Available) { return }
    try {
        $timestamp = [DateTimeOffset]::UtcNow.ToString('o')
        [IO.File]::AppendAllText($Log.Path, "$timestamp $Event" + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    } catch {
        $Log.Available = $false
        Write-Warning 'The operation log could not be written.'
    }
}

function Get-TreeEntries([string]$Source, [string]$RootId, [bool]$IsBackup, $WorkspaceFilter, [string]$LogDirectory) {
    $todo = [Collections.Generic.Stack[object]]::new()
    $todo.Push(@{ Path=$Source; Included=$true })
    while ($todo.Count) {
        $folder = $todo.Pop()
        foreach ($entry in Get-ChildItem -LiteralPath $folder.Path -Force) {
            if ($LogDirectory -and $entry.FullName -eq $LogDirectory) { continue }
            $included = $folder.Included
            if ($WorkspaceFilter -and $entry.PSIsContainer -and $WorkspaceFilter.Boundaries.ContainsKey($entry.FullName)) {
                $included = $WorkspaceFilter.Boundaries[$entry.FullName]
            }
            if (!$included -and (!$entry.PSIsContainer -or !($WorkspaceFilter.Selected | Where-Object { In-Tree $_ $entry.FullName } | Select-Object -First 1))) { continue }
            $relative = Get-Relative $entry.FullName $Source
            if ($IsBackup -and $RootId -eq 'home' -and $relative -in @('electron-user-data', 'desktop-next-location.json')) { continue }
            $isLink = [bool]($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)
            $skipReason = ''
            if ($IsBackup -and $RootId -ne 'home' -and $entry.PSIsContainer -and
                ($entry.Name -like '.pytest-run-*' -or $entry.Name -like 'pytest-cache-files-*' -or $relative -match '^\.tools\\native-tools\\downloads\\tmp[a-z0-9_]+$')) {
                $skipReason = 'temporary test or download directory'
            }
            [pscustomobject]@{ Entry=$entry; Relative=$relative; IsLink=$isLink; SkipReason=$skipReason }
            if ($entry.PSIsContainer -and !$isLink -and !$skipReason) { $todo.Push(@{ Path=$entry.FullName; Included=$included }) }
        }
    }
}

function Start-TransferProgress([string]$Activity, $Roots, [bool]$IsBackup, $WorkspaceFilter, [string]$LogDirectory) {
    $progress = @{
        Activity=$Activity; TotalBytes=[long]0; WrittenBytes=[long]0; TotalFiles=0; WrittenFiles=0
        Visible=($ProgressPreference -ne 'SilentlyContinue' -and ![Console]::IsOutputRedirected)
        Timer=[Diagnostics.Stopwatch]::StartNew()
    }
    try {
        foreach ($root in $Roots) {
            if ($progress.Visible) { Write-Progress -Activity $Activity -Status "Scanning $($root.Id)..." }
            Get-TreeEntries $root.Path $root.Id $IsBackup $WorkspaceFilter $LogDirectory | ForEach-Object {
                if (!$_.IsLink -and !$_.SkipReason -and !$_.Entry.PSIsContainer) {
                    $progress.TotalBytes += $_.Entry.Length
                    $progress.TotalFiles++
                }
            }
        }
    } catch {
        Stop-TransferProgress $progress
        throw
    }
    return $progress
}

function Show-TransferProgress($Progress, [string]$Phase, [switch]$Force, [switch]$Complete) {
    if (!$Progress.Visible -or (!$Force -and !$Complete -and $Progress.Timer.ElapsedMilliseconds -lt 150)) { return }
    $percent = if ($Complete) { 100 } elseif ($Progress.TotalBytes -gt 0) {
        [int][Math]::Min(99, [Math]::Floor(100.0 * $Progress.WrittenBytes / $Progress.TotalBytes))
    } elseif ($Progress.TotalFiles -gt 0) {
        [int][Math]::Min(99, [Math]::Floor(100.0 * $Progress.WrittenFiles / $Progress.TotalFiles))
    } else { 0 }
    $status = '{0}  {1}%  |  {2:N0}/{3:N0} files  |  {4:N1}/{5:N1} MiB' -f $Phase, $percent,
        $Progress.WrittenFiles, $Progress.TotalFiles, ($Progress.WrittenBytes / 1MB), ($Progress.TotalBytes / 1MB)
    Write-Progress -Activity $Progress.Activity -Status $status -PercentComplete $percent
    $Progress.Timer.Restart()
}

function Stop-TransferProgress($Progress) {
    if ($Progress.Visible) { Write-Progress -Activity $Progress.Activity -Completed }
}

function Copy-Tree([string]$Source, [string]$Destination, [string]$RootId, $State, $Progress, $WorkspaceFilter, [string]$LogDirectory) {
    [void][IO.Directory]::CreateDirectory($Destination)
    Get-TreeEntries $Source $RootId ($null -ne $State) $WorkspaceFilter $LogDirectory | ForEach-Object {
        $entry = $_.Entry
        $relative = $_.Relative
        if ($_.SkipReason) {
            $State.Skipped.Add([pscustomobject]@{Root=$RootId; Path=$relative; Reason=$_.SkipReason})
        } elseif ($_.IsLink) {
            if ($null -eq $State) { throw 'Unexpected linked file in the migration package.' }
            $target = @($entry.Target)[0]
            $linkPath = $null
            if ($entry.PSIsContainer -and $entry.LinkType -in @('Junction','SymbolicLink') -and $target) {
                # Windows PowerShell 5 can render a local NT junction path with a Global prefix.
                $target = $target -replace '^(?:Global\\|\\\?\?\\|\\\\\?\\)(?=[A-Za-z]:[\\/])', ''
                if (![IO.Path]::IsPathRooted($target)) { $target = [IO.Path]::Combine((Split-Path -Parent $entry.FullName), $target) }
                if ($target -match '^[A-Za-z]:[\\/]' -and !(Test-NetworkDrive $target) -and [IO.Directory]::Exists($target)) { $linkPath = Normalize-Path $target }
            }
            $targetRoot = $null
            if ($linkPath) {
                $targetRoot = $State.Roots | Where-Object { In-Tree $linkPath $_.Path } | Select-Object -First 1
            }
            if ($null -ne $targetRoot) {
                $State.Links.Add([pscustomobject]@{
                    Root=$RootId; Path=$relative; TargetRoot=$targetRoot.Id
                    TargetPath=(Get-Relative $linkPath $targetRoot.Path)
                })
            } else {
                $State.Skipped.Add([pscustomobject]@{Root=$RootId; Path=$relative; Reason='unresolved or external reparse point'})
            }
        } else {
            $out = Join-Relative $Destination $relative
            if ($entry.PSIsContainer) { [void][IO.Directory]::CreateDirectory($out) }
            else {
                [IO.File]::Copy($entry.FullName, $out, $false)
                $Progress.WrittenBytes += $entry.Length
                $Progress.WrittenFiles++
                Show-TransferProgress $Progress "Writing $RootId"
            }
        }
    }
}

function Assert-ApiFile([string]$Source, [string]$Destination) {
    foreach ($name in @('.credentials.yaml', '.env')) {
        $from = Join-Path $Source $name
        if (![IO.File]::Exists($from)) { continue }
        $to = Join-Path $Destination $name
        if (![IO.File]::Exists($to) -or (Get-FileHash -LiteralPath $from -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $to -Algorithm SHA256).Hash) {
            throw 'A DSH credential or environment file did not copy intact.'
        }
    }
}

function New-Backup([string]$PackagePath, [string]$Source, $Workspaces, $Selection, $Log) {
    Assert-PlainAncestors $Source
    if (![IO.File]::Exists((Join-Path $Source 'profiles\desktop\package.json'))) { throw 'Select the current DSH NEXT data directory with -DataRoot.' }
    $indexPath = Join-Path $Source 'storages\workspace.json'
    $index = if ([IO.File]::Exists($indexPath)) { Read-Json $indexPath }
    if ($null -eq $Workspaces) { $Workspaces = @(Get-BackupWorkspaces $Source $index) }
    if ($null -eq $Selection) {
        $Selection = @{ Paths=@($Workspaces | Where-Object Availability -eq 'Selectable' | ForEach-Object Path) }
    }
    $selected = @($Selection.Paths | Where-Object { $_ })
    $boundaries = @{}
    $roots = [Collections.Generic.List[object]]::new()
    $roots.Add([pscustomobject]@{Id='home'; Path=$Source})
    foreach ($workspace in $Workspaces) {
        if ($workspace.Availability -ne 'Selectable') { continue }
        $path = $workspace.Path
        $boundaries[$path] = $path -in $selected
        if (!$boundaries[$path] -or ($roots | Where-Object { In-Tree $path $_.Path })) { continue }
        $roots.Add([pscustomobject]@{Id=('workspace-' + $roots.Count); Path=$path})
    }
    $missing = @($Workspaces | Where-Object Availability -eq 'Missing' | ForEach-Object Path)
    $includedWorkspaces = @($Workspaces | Where-Object { $_.Availability -eq 'IncludedInHome' } | ForEach-Object Path) + $selected
    $filter = @{ Boundaries=$boundaries; Selected=$selected }
    $logDirectory = if ($Log) { Split-Path -Parent $Log.Path }
    Write-OperationLog $Log "plan available=$($boundaries.Count) selected=$($selected.Count) missing=$($missing.Count) unavailable=$(@($Workspaces | Where-Object Availability -eq 'Unsupported').Count) roots=$($roots.Count)"
    foreach ($workspace in $selected) { Assert-PlainAncestors $workspace }
    foreach ($root in $roots) {
        Assert-PlainAncestors $root.Path
        if ((In-Tree $PackagePath $root.Path) -or (In-Tree $root.Path $PackagePath)) {
            throw 'Put the backup on a drive or folder outside all backed-up sources.'
        }
    }
    Assert-PlainAncestors $PackagePath
    if (Test-Path -LiteralPath $PackagePath) { throw 'Choose a new package folder name.' }
    $partial = Join-Path (Split-Path -Parent $PackagePath) ('.dsh-backup-partial-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    [void][IO.Directory]::CreateDirectory($partial)
    $state = @{Roots=$roots; Links=[Collections.Generic.List[object]]::new(); Skipped=[Collections.Generic.List[object]]::new()}
    Write-Host "Backup staging folder: $partial"
    Write-OperationLog $Log 'scan started'
    $progress = Start-TransferProgress 'DSH backup' $roots $true $filter $logDirectory
    Write-OperationLog $Log "copy started files=$($progress.TotalFiles)"
    try {
        foreach ($root in $roots) {
            Show-TransferProgress $progress "Writing $($root.Id)" -Force
            Copy-Tree $root.Path (Join-Path $partial $root.Id) $root.Id $state $progress $filter $logDirectory
        }
        Show-TransferProgress $progress 'Checking credential files and finalizing backup' -Force
        Write-OperationLog $Log "finalize started files=$($progress.WrittenFiles) skipped=$($state.Skipped.Count)"
        Assert-ApiFile $Source (Join-Path $partial 'home')
        if ($null -ne $index) {
            foreach ($record in @($index.tables.workspaces.PSObject.Properties)) {
                if ((Get-WorkspacePath $record.Value.path) -notin $includedWorkspaces) {
                    $index.tables.workspaces.PSObject.Properties.Remove($record.Name)
                }
            }
            Write-Json (Join-Path $partial 'home\storages\workspace.json') $index
        }
        $links = @($state.Links | Where-Object {
            $targetRoot = Join-Path $partial $_.TargetRoot
            if ([IO.Directory]::Exists((Join-Relative $targetRoot $_.TargetPath))) { $true }
            else {
                $state.Skipped.Add([pscustomobject]@{Root=$_.Root; Path=$_.Path; Reason='directory link target outside the copied payload'})
                $false
            }
        })
        [IO.File]::Copy($PSCommandPath, (Join-Path $partial 'Move-Dsh.ps1'))
        $restoreLauncher = Join-Path $PSScriptRoot 'Restore-DSH.cmd'
        if ([IO.File]::Exists($restoreLauncher)) { [IO.File]::Copy($restoreLauncher, (Join-Path $partial 'Restore-DSH.cmd')) }
        Write-Json (Join-Path $partial 'migration.json') @{
            Version=1; Roots=@($roots.ToArray()); Workspaces=$includedWorkspaces; Missing=$missing
            Links=$links; Skipped=@($state.Skipped.ToArray())
            ApiFilePresent=[IO.File]::Exists((Join-Path $partial 'home\.credentials.yaml'))
            DotEnvPresent=[IO.File]::Exists((Join-Path $partial 'home\.env'))
            CredentialFileHashes = @(
                foreach ($name in @('.credentials.yaml', '.env')) {
                    $file = Join-Path (Join-Path $partial 'home') $name
                    if ([IO.File]::Exists($file)) {
                        [pscustomobject]@{ Name=$name; SHA256=(Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash }
                    }
                }
            )
        }
        Assert-PlainAncestors $PackagePath
        [IO.Directory]::Move($partial, $PackagePath)
        Show-TransferProgress $progress 'Backup complete' -Complete
    } finally { Stop-TransferProgress $progress }
    Write-Host "Backup ready: $PackagePath"
    Write-Host "Roots: $($roots.Count); missing workspace paths: $($missing.Count); skipped entries: $($state.Skipped.Count). See migration.json."
}

function Open-Package([string]$PackagePath) {
    Assert-PlainAncestors $PackagePath
    $manifest = Read-Json (Join-Path $PackagePath 'migration.json')
    if ($manifest.Version -ne 1 -or @($manifest.Roots).Count -eq 0 -or $manifest.Roots[0].Id -ne 'home') { throw 'Unrecognized migration package.' }
    if ($manifest.ApiFilePresent -and ![IO.File]::Exists((Join-Path $PackagePath 'home\.credentials.yaml'))) { throw 'The credential file is missing from this package.' }
    if ($manifest.DotEnvPresent -and ![IO.File]::Exists((Join-Path $PackagePath 'home\.env'))) { throw 'The Home environment file is missing from this package.' }
    foreach ($checksum in $manifest.CredentialFileHashes) {
        if ($checksum.Name -notin @('.credentials.yaml', '.env')) { throw 'Invalid credential checksum entry.' }
        $file = Join-Path (Join-Path $PackagePath 'home') $checksum.Name
        if (![IO.File]::Exists($file) -or (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $checksum.SHA256) {
            throw 'A credential file failed the migration package integrity check.'
        }
    }
    $seen = @{}
    foreach ($root in $manifest.Roots) {
        if ($root.Id -notmatch '^(home|workspace-[1-9][0-9]*)$' -or $seen.ContainsKey($root.Id)) { throw 'Invalid package root entry.' }
        $seen.Add($root.Id, $true)
        $root.Path = Normalize-Path $root.Path
        $payload = Join-Path $PackagePath $root.Id
        if (![IO.Directory]::Exists($payload)) { throw 'A package payload folder is missing.' }
        Assert-PlainAncestors $payload
    }
    return $manifest
}

function Restore-Backup([string]$PackagePath, $Manifest, [string]$Destination, $Log) {
    Write-OperationLog $Log "plan roots=$(@($Manifest.Roots).Count) links=$(@($Manifest.Links).Count)"
    $targets = @{home=$Destination}
    $fallbackRoot = ''
    foreach ($root in $Manifest.Roots | Select-Object -Skip 1) {
        $targets[$root.Id] = $root.Path
        if ($WorkspaceBase) {
            $leaf = Split-Path -Leaf $root.Path
            $targets[$root.Id] = Join-Relative (Normalize-Path $WorkspaceBase) ("$($root.Id)-$leaf")
        } elseif (![IO.Directory]::Exists([IO.Path]::GetPathRoot($root.Path)) -or
                  (Test-Path -LiteralPath $root.Path) -or (In-Tree $root.Path $Destination) -or (In-Tree $Destination $root.Path)) {
            if (!$fallbackRoot) {
                $fallbackRoot = Normalize-Path (Join-Path $env:USERPROFILE ('DSH-Projects-' + (Get-Date -Format 'yyyyMMdd-HHmmss')))
            }
            $leaf = Split-Path -Leaf $root.Path
            $targets[$root.Id] = Join-Relative $fallbackRoot ("$($root.Id)-$leaf")
        }
    }
    foreach ($root in $Manifest.Roots) {
        $target = $targets[$root.Id]
        Assert-PlainAncestors $target
        if (Test-Path -LiteralPath $target) { throw "Restore would overwrite an existing folder or file: $target. Choose another destination or retain it as a separate copy." }
        if (![IO.Directory]::Exists([IO.Path]::GetPathRoot($target))) { throw "Restore drive unavailable: $target. Add that drive or use -WorkspaceBase." }
        if ((In-Tree $target $PackagePath) -or (In-Tree $PackagePath $target)) { throw 'The restore destination overlaps the backup package.' }
        foreach ($other in $Manifest.Roots) {
            if ($other.Id -ne $root.Id -and (In-Tree $target $targets[$other.Id])) { throw 'Restore destination roots overlap.' }
        }
    }
    $payloads = foreach ($root in $Manifest.Roots) {
        [pscustomobject]@{ Id=$root.Id; Path=(Join-Path $PackagePath $root.Id) }
    }
    Write-OperationLog $Log 'scan started'
    $progress = Start-TransferProgress 'DSH restore' $payloads $false
    Write-OperationLog $Log "copy started files=$($progress.TotalFiles)"
    try {
        $stages = @{}
        foreach ($payload in $payloads) {
            $stages[$payload.Id] = Join-Path (Split-Path -Parent $targets[$payload.Id]) ('.dsh-restore-partial-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
            Show-TransferProgress $progress "Writing $($payload.Id)" -Force
            Copy-Tree $payload.Path $stages[$payload.Id] $payload.Id $null $progress
        }
        Show-TransferProgress $progress 'Checking credential files and restoring directory links' -Force
        Write-OperationLog $Log "finalize started files=$($progress.WrittenFiles)"
        Assert-ApiFile (Join-Path $PackagePath 'home') $stages.home
        $linkPlan = foreach ($record in $Manifest.Links) {
            if (!$targets.ContainsKey($record.Root) -or !$targets.ContainsKey($record.TargetRoot) -or !$record.Path) { throw 'Invalid link record in package.' }
            [pscustomobject]@{
                Path = Join-Relative $targets[$record.Root] $record.Path
                Target = Join-Relative $targets[$record.TargetRoot] $record.TargetPath
                Display = "$($record.Root)/$($record.Path)"
            }
        }
        foreach ($root in $Manifest.Roots) {
            Assert-PlainAncestors $targets[$root.Id]
            [IO.Directory]::Move($stages[$root.Id], $targets[$root.Id])
        }
        $unrestored = 0
        foreach ($link in $linkPlan) {
            try {
                Assert-PlainAncestors $link.Path
                if (![IO.Directory]::Exists($link.Target) -or (Test-Path -LiteralPath $link.Path)) { throw 'Invalid junction destination or target.' }
                [void](New-Item -ItemType Junction -Path $link.Path -Target $link.Target)
            } catch {
                $unrestored++
                Write-Warning "Junction requires manual repair: $($link.Display)"
            }
        }
        Write-OperationLog $Log "junctions attempted=$(@($Manifest.Links).Count) unresolved=$unrestored"
        Show-TransferProgress $progress 'Restore complete' -Complete
    } finally { Stop-TransferProgress $progress }
    Write-Host "DSH data directory ready: $Destination"
    Write-Host "Unrestored directory links: $unrestored. Pre-existing source exclusions are listed in migration.json."
    foreach ($root in $Manifest.Roots) {
        if ($targets[$root.Id] -ne $root.Path) { Write-Warning "Path changed for $($root.Id). New path: $($targets[$root.Id])" }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if (!$Mode) { throw 'Choose -Mode Backup, Restore, or Verify.' }
    if ($Mode -eq 'Verify') {
        if (!$Package) { $Package = $PSScriptRoot }
        $manifest = Open-Package (Normalize-Path $Package)
        Write-Host "Package opens. DSH credential file: $($manifest.ApiFilePresent). DSH .env file: $($manifest.DotEnvPresent). Root folders: $(@($manifest.Roots).Count)."
        return
    }
    if ($Mode -eq 'Backup') {
        Write-Host '请务必阅读使用说明后再运行脚本！！' -ForegroundColor Yellow
        Write-Host 'Please read the instructions before running this script!!' -ForegroundColor Yellow
        Write-Host ''
    }
    $version = '0.1.0'
    $log = $null
    $result = 'cancelled'
    $phase = 'startup'
    try {
        try {
            $logDirectory = Normalize-Path (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'DSH-Windows-Migration\Logs')
            Assert-PlainAncestors $logDirectory
            [void][IO.Directory]::CreateDirectory($logDirectory)
            $logName = '{0}-{1}-{2}.log' -f $Mode.ToLowerInvariant(), (Get-Date -Format 'yyyyMMdd-HHmmss'), [guid]::NewGuid().ToString('N').Substring(0, 8)
            $log = @{ Path=(Join-Path $logDirectory $logName); Available=$true }
            Write-OperationLog $log "started program=$version operation=$Mode"
        } catch { Write-Warning 'The operation log could not be created.' }
        if (Get-Process -Name 'DSH NEXT','dsh','dsh-next' -ErrorAction SilentlyContinue) {
            throw 'Exit DSH completely, including the system-tray icon, then run this command again.'
        }
        if ($Mode -eq 'Backup') {
            $phase = 'select-workspaces'
            $source = Get-DshDataRoot
            Assert-PlainAncestors $source
            if (![IO.File]::Exists((Join-Path $source 'profiles\desktop\package.json'))) { throw 'Select the current DSH NEXT data directory with -DataRoot.' }
            $indexPath = Join-Path $source 'storages\workspace.json'
            $index = if ([IO.File]::Exists($indexPath)) { Read-Json $indexPath }
            $workspaces = @(Get-BackupWorkspaces $source $index)
            $selection = $null
            if ($Interactive) {
                $selection = Select-BackupWorkspaces $workspaces
                if ($null -eq $selection) { return }
            }
            if (!$Package) {
                $phase = 'select-destination'
                Add-Type -AssemblyName System.Windows.Forms
                $dialog = [Windows.Forms.FolderBrowserDialog]::new()
                $dialog.Description = 'Choose a backup location outside your DSH data and projects. Use an encrypted drive for API keys.'
                try {
                    if ($dialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return }
                    $Package = Join-Path $dialog.SelectedPath ('DSH-Backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
                } finally { $dialog.Dispose() }
            }
            $phase = 'backup'
            New-Backup (Normalize-Path $Package) $source $workspaces $selection $log
        } else {
            $phase = 'open-package'
            if (!$Package) { $Package = $PSScriptRoot }
            $packagePath = Normalize-Path $Package
            $manifest = Open-Package $packagePath
            $phase = 'restore'
            if ($DataRoot) { $destination = Normalize-Path $DataRoot }
            else {
                $destination = Normalize-Path (Join-Path $env:USERPROFILE '.dsh')
                if (Test-Path -LiteralPath $destination) {
                    $destination = Normalize-Path (Join-Path $env:USERPROFILE ('DSH-Restored-' + (Get-Date -Format 'yyyyMMdd-HHmmss')))
                }
            }
            Restore-Backup $packagePath $manifest $destination $log
            Write-Host 'Open DSH NEXT. If the data directory differs, use Settings > Desktop Settings > Change data directory.'
        }
        $result = 'completed'
    } catch {
        $result = 'failed'
        Write-OperationLog $log "error phase=$phase type=$($_.Exception.GetType().Name)"
        Write-Host $_.Exception.Message -ForegroundColor Red
        exit 1
    } finally {
        Write-OperationLog $log "finished result=$result phase=$phase"
        if ($log -and $log.Available) { Write-Host "Operation log: $($log.Path)" }
    }
}
