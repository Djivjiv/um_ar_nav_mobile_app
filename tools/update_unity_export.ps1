<#
.SYNOPSIS
    Refreshes android/unityLibrary from a fresh Unity "Export Project" build and
    re-applies this project's edits to it.

.DESCRIPTION
    Usage (from anywhere; Windows PowerShell 5.1 or PowerShell 7):
        powershell -ExecutionPolicy Bypass -File tools\update_unity_export.ps1 -ExportPath "D:\UnityExport"

    -ExportPath is the folder Unity exported to, i.e. the one that CONTAINS the
    "unityLibrary" folder (normally next to "launcher", "shared",
    "gradle.properties" and "settings.gradle"). If you pass the unityLibrary
    folder itself, the script uses it directly.

    What it does:
      1. Mirrors <ExportPath>\unityLibrary onto android\unityLibrary with
         robocopy /E /MIR. robocopy handles paths over 260 characters, which the
         IL2CPP sources need. /MIR DELETES everything in android\unityLibrary
         that the export lacks, including build outputs (build\, .cxx\,
         libil2cpp.so). Gradle regenerates those on the next build.
      2. Re-applies the edits listed below to the copied manifests.
      3. Prints the size of android\unityLibrary and checks that no manifest in
         it has android:process or a MAIN/LAUNCHER intent filter. Exits 1 if
         that check fails.
      4. Prints a WARNING when the export needs something that android\shared,
         android\gradle.properties or android\settings.gradle.kts lacks. It
         never changes those files or anything else outside android\unityLibrary.

    Edits re-applied inside android\unityLibrary. They are made to
    src\main\AndroidManifest.xml and to the AndroidManifest.xml of each
    *.androidlib sub-module, such as xrmanifest.androidlib:
      E1. Remove every <intent-filter> under an <activity>/<activity-alias> that
          has action android.intent.action.MAIN or category LAUNCHER /
          LEANBACK_LAUNCHER. Unity puts one on UnityPlayerGameActivity, so without
          this edit the phone shows a second launcher icon that opens Unity
          without Flutter.
      E2. android:exported="false" on com.unity3d.player.UnityPlayerGameActivity
          (and UnityPlayerActivity, used by older exports). Only UnityBridge.kt
          starts it, with an explicit intent.
      E3. Remove android:process from every element. Unity must run in the app's
          process, otherwise UnityBridge's MethodChannel/EventChannel and
          UnityPlayer.UnitySendMessage cannot reach it (see the comment in
          android\app\src\main\AndroidManifest.xml).

    No other file inside android\unityLibrary was hand-edited after the last
    export was copied in. build.gradle, proguard-unity.txt, libs\ and
    xrmanifest.androidlib\ are Unity's output as exported. The old placeholder
    android\unityLibrary\README.txt was deleted on purpose, and /MIR keeps it
    deleted.

    These settings live OUTSIDE the folder. The script checks them but does not
    change them:
      - android\shared\*.gradle: copied from the export's "shared" folder. The
        build.gradle files apply them with ../shared/....
      - android\gradle.properties: unityStreamingAssets, unity.androidSdkPath,
        unity.androidNdkPath, disable-abi-filtering=true.
      - android\settings.gradle.kts: includes :unityLibrary and
        :unityLibrary:xrmanifest.androidlib.
      - android\build.gradle.kts: flatDir for unityLibrary\libs, NDK path.
      - android\app\build.gradle.kts: abiFilters arm64-v8a, NDK path.
      - .gitignore: ignores unityLibrary build outputs.

    Stop Gradle first (android\gradlew --stop) and close Android Studio, or
    robocopy may not be able to delete locked files in build\ or .cxx\.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ExportPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$AndroidNs = 'http://schemas.android.com/apk/res/android'
$UnityActivityNames = @(
    'com.unity3d.player.UnityPlayerGameActivity',
    'com.unity3d.player.UnityPlayerActivity'
)
$script:Warnings = New-Object System.Collections.Generic.List[string]
function Add-Warning([string]$Message) {
    $script:Warnings.Add($Message)
    Write-Host "WARNING: $Message" -ForegroundColor Yellow
}

# ---------------------------------------------------------------- paths ---
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$AndroidDir  = Join-Path $ProjectRoot 'android'
$Target      = Join-Path $AndroidDir 'unityLibrary'

if (-not (Test-Path -LiteralPath $ExportPath -PathType Container)) {
    throw "ExportPath not found: $ExportPath"
}
$ExportPath = (Resolve-Path -LiteralPath $ExportPath).Path.TrimEnd('\')

if (Test-Path -LiteralPath (Join-Path $ExportPath 'unityLibrary') -PathType Container) {
    $Source = Join-Path $ExportPath 'unityLibrary'
} elseif ((Split-Path $ExportPath -Leaf) -eq 'unityLibrary') {
    $Source = $ExportPath
    Write-Host "ExportPath is the unityLibrary folder itself; using it directly."
} else {
    throw "No 'unityLibrary' folder in $ExportPath. Pass the folder Unity exported to."
}
$ExportRoot = Split-Path $Source -Parent

$hasBuildFile = (Test-Path -LiteralPath (Join-Path $Source 'build.gradle')) -or
                (Test-Path -LiteralPath (Join-Path $Source 'build.gradle.kts'))
if (-not $hasBuildFile -or -not (Test-Path -LiteralPath (Join-Path $Source 'src\main\AndroidManifest.xml'))) {
    throw "$Source does not look like a Unity unityLibrary export (needs build.gradle and src\main\AndroidManifest.xml)."
}
if ($Source.TrimEnd('\') -ieq $Target.TrimEnd('\')) {
    throw "ExportPath points at this project's own android\unityLibrary."
}

Write-Host "Project : $ProjectRoot"
Write-Host "Source  : $Source"
Write-Host "Target  : $Target"
Write-Host ""

# ------------------------------------------------------------- 1. copy ---
Write-Host "== Mirroring export into android\unityLibrary (robocopy /E /MIR) ..."
& robocopy $Source $Target /E /MIR /R:2 /W:2 /NFL /NDL /NP /NJH | Out-Host
$rc = $LASTEXITCODE
# robocopy: 0-7 = success (bit flags), 8+ = at least one failure.
if ($rc -ge 8) {
    throw "robocopy failed with exit code $rc. Stop Gradle (android\gradlew --stop) / Android Studio and retry."
}
Write-Host "robocopy exit code $rc (OK)."
Write-Host ""

# ------------------------------------------------------ 2. re-apply edits ---
function Get-UnityManifests {
    $list = @()
    $main = Join-Path $Target 'src\main\AndroidManifest.xml'
    if (Test-Path -LiteralPath $main) { $list += $main }
    # Sub-modules sit directly in unityLibrary, so no deep recursion is needed
    # (deep recursion into Il2CppOutputProject runs into long paths).
    foreach ($dir in @(Get-ChildItem -LiteralPath $Target -Directory -Filter '*.androidlib')) {
        foreach ($rel in @('AndroidManifest.xml', 'src\main\AndroidManifest.xml')) {
            $p = Join-Path $dir.FullName $rel
            if (Test-Path -LiteralPath $p) { $list += $p }
        }
    }
    return $list
}

function Open-Manifest([string]$Path) {
    $doc = New-Object System.Xml.XmlDocument
    $doc.PreserveWhitespace = $true
    $doc.Load($Path)
    $nsm = New-Object System.Xml.XmlNamespaceManager($doc.NameTable)
    $nsm.AddNamespace('android', $AndroidNs)
    return @{ Doc = $doc; Ns = $nsm }
}

$LauncherFilterXPath =
    "//activity/intent-filter[action/@android:name='android.intent.action.MAIN' or " +
    "category/@android:name='android.intent.category.LAUNCHER' or " +
    "category/@android:name='android.intent.category.LEANBACK_LAUNCHER'] | " +
    "//activity-alias/intent-filter[action/@android:name='android.intent.action.MAIN' or " +
    "category/@android:name='android.intent.category.LAUNCHER' or " +
    "category/@android:name='android.intent.category.LEANBACK_LAUNCHER']"

function Remove-NodeWithIndent([System.Xml.XmlNode]$Node) {
    $prev = $Node.PreviousSibling
    if ($null -ne $prev -and $prev.NodeType -eq [System.Xml.XmlNodeType]::Whitespace) {
        [void]$Node.ParentNode.RemoveChild($prev)
    }
    [void]$Node.ParentNode.RemoveChild($Node)
}

$manifests = @(Get-UnityManifests)
$unityActivityFound = $false
Write-Host "== Re-applying edits to $($manifests.Count) manifest(s)"
foreach ($m in $manifests) {
    $x = Open-Manifest $m; $doc = $x.Doc; $nsm = $x.Ns
    $filters = 0; $exported = 0; $process = 0

    # E1: drop MAIN/LAUNCHER intent filters.
    foreach ($f in @($doc.SelectNodes($LauncherFilterXPath, $nsm))) {
        Remove-NodeWithIndent $f; $filters++
    }

    # E2: exported="false" on the Unity activity.
    foreach ($a in @($doc.SelectNodes('//activity', $nsm))) {
        if ($UnityActivityNames -contains $a.GetAttribute('name', $AndroidNs)) {
            if ($m -like '*\src\main\AndroidManifest.xml' -and $m -notlike '*.androidlib*') {
                $unityActivityFound = $true
            }
            if ($a.GetAttribute('exported', $AndroidNs) -ne 'false') {
                [void]$a.SetAttribute('exported', $AndroidNs, 'false'); $exported++
            }
        }
    }

    # E3: no android:process anywhere.
    foreach ($n in @($doc.SelectNodes('//*[@android:process]', $nsm))) {
        $n.RemoveAttribute('process', $AndroidNs); $process++
    }

    if ($filters + $exported + $process -gt 0) { $doc.Save($m) }
    $rel = $m.Substring($Target.Length + 1)
    Write-Host ("  {0}: removed {1} launcher filter(s), set exported=false on {2} activity(ies), removed {3} android:process" -f $rel, $filters, $exported, $process)
}
if (-not $unityActivityFound) {
    Add-Warning ("src\main\AndroidManifest.xml declares neither " + ($UnityActivityNames -join ' nor ') +
                 ". UnityBridge.kt launches com.unity3d.player.UnityPlayerGameActivity, so update UNITY_ACTIVITY_CLASS if Unity renamed it.")
}
Write-Host ""

# ------------------------------------------------------------- 3. size ---
Write-Host "== Size of android\unityLibrary"
$probe = Join-Path ([System.IO.Path]::GetTempPath()) ('unitylib_size_probe_' + [guid]::NewGuid().ToString('N'))
# /L only lists files and copies nothing. robocopy is long-path safe, but Get-ChildItem on 5.1 is not.
$out = & robocopy $Target $probe /L /E /BYTES /NFL /NDL /NJH /R:0 /W:0
$bytesLine = $out | Where-Object { $_ -match '^\s*Bytes\s*:' } | Select-Object -First 1
$filesLine = $out | Where-Object { $_ -match '^\s*Files\s*:' } | Select-Object -First 1
if ($bytesLine -and $bytesLine -match 'Bytes\s*:\s*(\d+)') {
    $bytes = [int64]$Matches[1]
    $files = if ($filesLine -and $filesLine -match 'Files\s*:\s*(\d+)') { $Matches[1] } else { '?' }
    Write-Host ("  {0:N1} MB ({1:N0} bytes) in {2} files" -f ($bytes / 1MB), $bytes, $files)
} else {
    Write-Host "  Could not determine size (robocopy summary not parsed)."
}
Write-Host ""

# ------------------------------------------------------- 4. verification ---
Write-Host "== Manifest check"
$failed = $false
foreach ($m in @(Get-UnityManifests)) {
    $rel = $m.Substring($Target.Length + 1)
    $x = Open-Manifest $m; $doc = $x.Doc; $nsm = $x.Ns
    $proc = @($doc.SelectNodes('//*[@android:process]', $nsm)).Count
    $launch = @($doc.SelectNodes($LauncherFilterXPath, $nsm)).Count
    # Text check too, in case something the XPath misses (comments are ignored by XPath).
    $text = [System.IO.File]::ReadAllText($m)
    $textNoComments = [regex]::Replace($text, '<!--.*?-->', '', 'Singleline')
    $procText = ([regex]::Matches($textNoComments, 'android:process\s*=')).Count
    $launchText = ([regex]::Matches($textNoComments, 'android\.intent\.category\.(LEANBACK_)?LAUNCHER')).Count
    $ok = ($proc + $launch + $procText + $launchText) -eq 0
    if (-not $ok) { $failed = $true }
    $status = if ($ok) { 'PASS' } else { 'FAIL' }
    Write-Host ("  [{0}] {1}: android:process={2}, LAUNCHER/MAIN filters={3}" -f $status, $rel, [Math]::Max($proc, $procText), [Math]::Max($launch, $launchText))
}
Write-Host ""

# -------------------------------- 5. warnings for files outside the folder ---
Write-Host "== Checking what the export needs outside android\unityLibrary"

# 5a. android\shared
$exportShared = Join-Path $ExportRoot 'shared'
$ourShared = Join-Path $AndroidDir 'shared'
$buildFiles = @(Get-ChildItem -LiteralPath $Target -Filter 'build.gradle*' -File)
$buildFiles += @(Get-ChildItem -LiteralPath $Target -Directory -Filter '*.androidlib' |
                 ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Filter 'build.gradle*' -File })
$buildText = ($buildFiles | ForEach-Object { [System.IO.File]::ReadAllText($_.FullName) }) -join "`n"

foreach ($match in [regex]::Matches($buildText, "apply\s+from\s*:\s*['""]\.\./shared/([^'""]+)['""]")) {
    $name = $match.Groups[1].Value
    if (-not (Test-Path -LiteralPath (Join-Path $ourShared $name))) {
        Add-Warning "unityLibrary applies ../shared/$name but android\shared\$name does not exist. Copy it from $exportShared."
    }
}
if (Test-Path -LiteralPath $exportShared -PathType Container) {
    foreach ($f in @(Get-ChildItem -LiteralPath $exportShared -File -Recurse)) {
        $rel = $f.FullName.Substring($exportShared.Length + 1)
        $ours = Join-Path $ourShared $rel
        if (-not (Test-Path -LiteralPath $ours)) {
            Add-Warning "Export has shared\$rel, which android\shared lacks."
        } elseif ((Get-FileHash -LiteralPath $f.FullName).Hash -ne (Get-FileHash -LiteralPath $ours).Hash) {
            Add-Warning "shared\$rel differs between the export and android\shared. Review it and copy it over if the new version is needed."
        }
    }
} else {
    Write-Host "  (no 'shared' folder next to the export; skipped the android\shared comparison)"
}

# 5b. android\gradle.properties
function Read-PropertyKeys([string]$Path) {
    $keys = @{}
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        if ($line -match '^\s*([^#!\s=:][^=:]*?)\s*[=:]\s*(.*)$') { $keys[$Matches[1].Trim()] = $Matches[2].Trim() }
    }
    return $keys
}
$ourPropsPath = Join-Path $AndroidDir 'gradle.properties'
$ourProps = Read-PropertyKeys $ourPropsPath
$exportPropsPath = Join-Path $ExportRoot 'gradle.properties'
if (Test-Path -LiteralPath $exportPropsPath) {
    $exportProps = Read-PropertyKeys $exportPropsPath
    foreach ($k in $exportProps.Keys) {
        if (-not $ourProps.ContainsKey($k)) {
            if ($k -like 'unity*') {
                Add-Warning "Export's gradle.properties sets '$k', which android\gradle.properties lacks."
            } else {
                Write-Host "  note: export's gradle.properties also sets '$k' (general Gradle/AndroidX flag, not in ours; usually not needed)."
            }
        }
    }
} else {
    Write-Host "  (no gradle.properties next to the export; checked only the properties build.gradle reads)"
}
# Properties that build.gradle reads directly.
$needed = New-Object System.Collections.Generic.HashSet[string]
foreach ($match in [regex]::Matches($buildText, "(?:getProperty|findProperty|property)\s*\(\s*['""]([^'""]+)['""]")) {
    [void]$needed.Add($match.Groups[1].Value)
}
if ($buildText -match '\bunityStreamingAssets\b') { [void]$needed.Add('unityStreamingAssets') }
foreach ($k in $needed) {
    if ($k -eq 'skipIl2CppBuild') { continue }   # optional test switch (hasProperty)
    if (-not $ourProps.ContainsKey($k)) {
        Add-Warning "unityLibrary\build.gradle reads property '$k', which android\gradle.properties lacks."
    }
}
foreach ($k in @('unity.androidSdkPath', 'unity.androidNdkPath')) {
    if ($ourProps.ContainsKey($k) -and $ourProps[$k] -and -not (Test-Path -LiteralPath $ourProps[$k])) {
        Add-Warning "android\gradle.properties $k points to a folder that does not exist: $($ourProps[$k])"
    }
}
if ($buildText -match 'ndkPath\s+["'']([^"'']+)["'']') {
    $exportNdk = $Matches[1]
    if ($ourProps.ContainsKey('unity.androidNdkPath') -and
        ($exportNdk.Replace('\', '/').TrimEnd('/') -ine $ourProps['unity.androidNdkPath'].Replace('\', '/').TrimEnd('/'))) {
        Add-Warning "unityLibrary\build.gradle ndkPath ($exportNdk) differs from android\gradle.properties unity.androidNdkPath ($($ourProps['unity.androidNdkPath'])). Was the export made with a different Unity editor version?"
    }
}
if ($buildText -match 'abiFilters\s+([^\r\n]+)') {
    $abis = $Matches[1]
    if ($abis -match 'armeabi-v7a|x86') {
        Add-Warning "The export now builds ABIs $abis. android\app\build.gradle.kts filters to arm64-v8a only, so update it too."
    }
}

# 5c. android\settings.gradle.kts
$settingsText = [System.IO.File]::ReadAllText((Join-Path $AndroidDir 'settings.gradle.kts'))
$subModules = New-Object System.Collections.Generic.HashSet[string]
foreach ($match in [regex]::Matches($buildText, "project\s*\(\s*['""]:unityLibrary:([^'""]+)['""]")) {
    [void]$subModules.Add($match.Groups[1].Value)
}
$exportSettings = @('settings.gradle', 'settings.gradle.kts') | ForEach-Object { Join-Path $ExportRoot $_ } |
                  Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if ($exportSettings) {
    foreach ($match in [regex]::Matches([System.IO.File]::ReadAllText($exportSettings), "['""]:?unityLibrary:([^'""]+)['""]")) {
        [void]$subModules.Add($match.Groups[1].Value)
    }
}
foreach ($s in $subModules) {
    if ($settingsText -notmatch [regex]::Escape(":unityLibrary:$s")) {
        Add-Warning "The export uses sub-module :unityLibrary:$s, but android\settings.gradle.kts does not include it."
    }
}
Write-Host ""

# ---------------------------------------------------------------- summary ---
if ($script:Warnings.Count -eq 0) {
    Write-Host "No warnings: android\shared, gradle.properties and settings.gradle.kts cover what the export needs." -ForegroundColor Green
} else {
    Write-Host "$($script:Warnings.Count) warning(s) above. The script did not change any file outside android\unityLibrary." -ForegroundColor Yellow
}
if ($failed) {
    Write-Host "Manifest check FAILED. See the [FAIL] lines above." -ForegroundColor Red
    exit 1
}
Write-Host "Done. Next: flutter build apk --debug (with the Unity SDK/JDK environment)." -ForegroundColor Green
exit 0
