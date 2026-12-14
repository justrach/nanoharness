# Run only on a disposable GitHub-hosted Windows runner. Test the actual default
# folders that the updater resolves, without /DIR or environment overrides.
param([Parameter(Mandatory)][string]$PortablePath)
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'The installer smoke test requires a disposable GitHub-hosted Windows runner'
}

$stage = (Resolve-Path -LiteralPath $PortablePath).Path
$manifest = Get-Content -Raw -LiteralPath (Join-Path (Split-Path $stage) 'manifest.json') | ConvertFrom-Json
if ((Split-Path $stage -Leaf) -cne "harness-$($manifest.version)-windows-x86_64") {
    throw 'The staged Windows package does not match the release version'
}
foreach ($artifact in @("$stage.exe", "$stage.zip")) {
    $name = Split-Path $artifact -Leaf
    if ((Get-FileHash -LiteralPath $artifact).Hash -ne $manifest.files.$name.sha256) {
        throw "Manifest hash mismatch for $name"
    }
}
if ((Get-FileHash -LiteralPath "$stage.exe").Hash -eq (Get-FileHash -LiteralPath (Join-Path $stage 'harness.exe')).Hash) {
    throw 'The standalone EXE is just the launcher. Running it alone cannot install the app.'
}

$install = Join-Path $env:LOCALAPPDATA 'Programs\Codegraff Harness'
$maintenance = "$install Uninstall"
$remove = Join-Path $maintenance 'unins000.exe'
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'CodeGraff.lnk'
function Get-CodeGraffRegistration {
    Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like 'CodeGraff*' -or $_.DisplayName -like 'Harness*' }
}
foreach ($path in @($install, $maintenance, $shortcut)) {
    if (Test-Path -LiteralPath $path) { throw "Refusing to overwrite $path" }
}
if (Get-CodeGraffRegistration) { throw 'Refusing to touch an existing installation' }

# Supply only the download. A setup program that expects a sibling ZIP or
# helper on disk must fail this test.
$scratch = Join-Path $env:RUNNER_TEMP "Setup smoke $([guid]::NewGuid())"
New-Item -ItemType Directory -Path $scratch | Out-Null
$setup = Join-Path $scratch 'CodeGraff-windows-x86_64.exe'
Copy-Item -LiteralPath "$stage.exe" -Destination $setup
$silent = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART')
$result = Start-Process -FilePath $setup -WorkingDirectory $scratch -ArgumentList ($silent + '/SP-') -Wait -PassThru
if ($result.ExitCode -ne 0) { throw "Install failed with exit code $($result.ExitCode)" }
if (-not (Test-Path -LiteralPath $remove -PathType Leaf)) { throw 'Missing external uninstaller' }

$required = @('harness.exe', 'harness-nano.exe', 'harness-engine.exe', 'WebView2Loader.dll', 'harness-update.json',
              'harness.ico', 'LICENSE', 'THIRD_PARTY_NOTICES.md', 'licenses\CodeGraff-LICENSE.txt')
function Assert-ManagedLayout {
    $registration = @(Get-CodeGraffRegistration)
    if ($registration.Count -ne 1 -or $registration[0].DisplayName -cnotlike 'CodeGraff*' -or
        $registration[0].UninstallString.Trim('"') -ne $remove) {
        throw 'Missing or incorrect CodeGraff per-user uninstall registration'
    }
    foreach ($name in $required) {
        $installed = Get-Item -LiteralPath (Join-Path $install $name)
        $expected = (Get-FileHash -LiteralPath (Join-Path $stage $name)).Hash
        if ($installed.Length -eq 0 -or (Get-FileHash -LiteralPath $installed.FullName).Hash -ne $expected) {
            throw "Bad installed payload for $name"
        }
    }
    # Settings copies the launcher as its update helper with a 32 MiB limit.
    if ((Get-Item -LiteralPath (Join-Path $install 'harness.exe')).Length -gt 32MB) {
        throw 'The launcher exceeds the Windows updater helper size limit'
    }
    $feed = Get-Content -Raw -LiteralPath (Join-Path $install 'harness-update.json') | ConvertFrom-Json
    if ($feed.releases_url -cne 'https://github.com/justrach/nanoharness/releases/latest/download') {
        throw 'Settings would reject this update feed'
    }
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
    if ($link.TargetPath -ne (Join-Path $install 'harness.exe') -or $link.Arguments) {
        throw 'Start menu shortcut must launch the installed app without arguments'
    }
    if ([Environment]::ExpandEnvironmentVariables($link.WorkingDirectory).TrimEnd('\') -ne (Split-Path $install)) {
        throw 'The Start menu shortcut must leave the app folder free for Settings to replace'
    }
}

$previous = "$install.previous-$([guid]::NewGuid())"
if (Test-Path -LiteralPath $previous) { throw 'Unexpected existing backup' }
try {
    Assert-ManagedLayout
    # The user's profile path can contain characters outside the ANSI code
    # page. Substitute a short-lived system program for the desktop and
    # discard its output with the scratch folder. Never print the host name.
    $unicode = Join-Path $scratch 'CodeGraff 日本語'
    New-Item -ItemType Directory -Path $unicode | Out-Null
    Copy-Item -LiteralPath (Join-Path $install 'harness.exe') -Destination $unicode
    Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\hostname.exe') -Destination (Join-Path $unicode 'harness-nano.exe')
    $probe = Start-Process -FilePath (Join-Path $unicode 'harness.exe') -WorkingDirectory $scratch `
        -RedirectStandardOutput (Join-Path $scratch 'probe.out') -RedirectStandardError (Join-Path $scratch 'probe.err') -Wait -PassThru
    if ($probe.ExitCode -ne 0) { throw 'CodeGraff could not launch its sibling from a Unicode folder' }
    # Running the download twice should repair one installation, preserving
    # unrelated files alongside the binaries.
    $marker = Join-Path $install "Synthetic notes $([guid]::NewGuid()).txt"
    Set-Content -LiteralPath $marker -Value 'Sample'
    $repair = Start-Process -FilePath $setup -WorkingDirectory $scratch -ArgumentList ($silent + '/SP-') -Wait -PassThru
    if ($repair.ExitCode -ne 0) { throw "Repeat install failed with exit code $($repair.ExitCode)" }
    if ((Get-Content -LiteralPath $marker) -cne 'Sample') { throw 'Repair overwrote an unrelated file' }
    Assert-ManagedLayout
    # Settings replaces the entire app folder. Recreate that boundary using
    # the packaged ZIP, then uninstall using the original registration.
    Move-Item -LiteralPath $install -Destination $previous
    [IO.Compression.ZipFile]::ExtractToDirectory("$stage.zip", $install)
    Assert-ManagedLayout
    Set-Content -LiteralPath $marker -Value 'New sample'
} finally {
    # Only execute the known path created by this setup, never a registry command.
    $result = Start-Process -FilePath $remove -ArgumentList $silent -Wait -PassThru
    if ($result.ExitCode -ne 0) { throw "Uninstall failed with exit code $($result.ExitCode)" }
    if (Test-Path -LiteralPath $previous) { Remove-Item -LiteralPath $previous -Recurse -Force }
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
if ((Get-CodeGraffRegistration) -or (Test-Path -LiteralPath $shortcut)) {
    throw 'Uninstall left a shortcut or registration behind'
}
foreach ($name in $required) {
    if (Test-Path -LiteralPath (Join-Path $install $name)) { throw "Uninstall left $name behind" }
}
if ((Get-Content -LiteralPath $marker) -cne 'New sample') { throw 'Uninstall removed an unrelated file' }
Remove-Item -LiteralPath $marker
Write-Host 'Windows setup, managed layout, ZIP replacement and uninstall passed'
