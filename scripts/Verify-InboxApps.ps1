#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Read-only audit of 17 Microsoft Inbox Apps, required frameworks and FOD.
.DESCRIPTION
  Distinguishes system-wide provisioning for new users from installed AppX.
  Invents no fixed framework versions; lists detected NET.Native, UI.Xaml,
  VCLibs and WindowsAppRuntime variants. A deployment manifest is required
  to PASS dependency-specific framework verification. No changes are made.
.PARAMETER ManifestPath
  Optional provisioning schema-1 JSON manifest from Provision-InboxApps.ps1.
  Without it, framework verification is NOT_CHECKED and exit code is 3.
.PARAMETER SkipFeatures
  Skip NetFx3, Print.Fax.Scan, and XPS.Viewer checks.
.PARAMETER CsvPath
  Optional UTF-8 detail CSV output.
.PARAMETER JsonPath
  Optional UTF-8 JSON status output.
#>
[CmdletBinding()]
param([switch]$SkipFeatures,[string]$CsvPath,[string]$JsonPath,[string]$ManifestPath)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Manifest-Contracts.ps1')
$mainApps=@(
  'Microsoft.StorePurchaseApp','Microsoft.WindowsStore','Microsoft.DesktopAppInstaller',
  'Microsoft.WindowsCalculator','Microsoft.Paint','Microsoft.WindowsNotepad',
  'Microsoft.ScreenSketch','Microsoft.WindowsCamera','Microsoft.Windows.Photos',
  'Microsoft.ZuneMusic','Microsoft.AV1VideoExtension','Microsoft.AVCEncoderVideoExtension',
  'Microsoft.VP9VideoExtensions','Microsoft.HEIFImageExtension',
  'Microsoft.WebpImageExtension','Microsoft.WebMediaExtensions','Microsoft.MPEG2VideoExtension'
)
function Save-Utf8([string]$file,[string]$value) {
    $parent=Split-Path -Parent $file
    if($parent -and -not (Test-Path -LiteralPath $parent)){throw "Output directory does not exist: $parent"}
    [IO.File]::WriteAllText([IO.Path]::GetFullPath($file),$value,(New-Object Text.UTF8Encoding($false)))
}
function Add-Row([string]$kind,[string]$name,[string]$status,[string]$details) {
    $script:rows.Add([pscustomobject]@{Kind=$kind;Name=$name;Status=$status;Details=$details})
}
try {
    $provisioned=@(Get-AppxProvisionedPackage -Online -ErrorAction Stop)
    $installed=@()
    try {$installed=@(Get-AppxPackage -AllUsers -ErrorAction Stop)}
    catch {Write-Warning ("Installed Appx inventory unavailable: " + $_.Exception.Message)}
    $rows=New-Object 'System.Collections.Generic.List[object]'
    foreach($name in $mainApps){
        $pm=@($provisioned | Where-Object {$_.DisplayName -ieq $name})
        $user=@($installed | Where-Object {$_.Name -ieq $name})
        if($pm.Count -eq 0){
            Add-Row 'App' $name 'MISSING' ("Provisioned=0; InstalledVariants={0}" -f $user.Count)
        }else{
            $versions=($pm | ForEach-Object {$_.Version} | Sort-Object -Unique) -join ','
            Add-Row 'App' $name 'PASS' ("Provisioned={0}; Versions={1}; InstalledVariants={2}" -f $pm.Count,$versions,$user.Count)
        }
    }
    $rx='^(Microsoft\.NET\.Native\.(Framework|Runtime)\.|Microsoft\.UI\.Xaml\.|Microsoft\.VCLibs\.|Microsoft\.WindowsAppRuntime\.)'
    $fwi=@($installed | Where-Object {$_.Name -match $rx})
    $fwp=@($provisioned | Where-Object {$_.DisplayName -match $rx})
    $allNames=@()
    $allNames+=@($fwi | ForEach-Object {$_.Name})
    $allNames+=@($fwp | ForEach-Object {$_.DisplayName})
    $frameworkNames=@($allNames | Where-Object {$_} | Sort-Object -Unique)
    foreach($name in $frameworkNames){
        $ic=@($fwi | Where-Object {$_.Name -eq $name}).Count
        $pc=@($fwp | Where-Object {$_.DisplayName -eq $name}).Count
        Add-Row 'Framework' $name 'INFO' ("Installed variants={0}; Provisioned variants={1}" -f $ic,$pc)
    }
    if($frameworkNames.Count -eq 0){
        Add-Row 'Framework' 'Microsoft framework inventory' 'WARN' 'No NET.Native/UI.Xaml/VCLibs entries found; dependency requirements differ by package.'
    }
    # A plain installed/provisioned inventory does NOT establish which framework
    # packages each app actually needs. Derive mandatory checks from the same
    # user-supplied deployment manifest used for provisioning.
    $frameworkValidation='NOT_CHECKED'
    if(-not [string]::IsNullOrWhiteSpace($ManifestPath)){
        if(-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)){
            throw "Manifest not found: $ManifestPath"
        }
        $manifest=Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
        if(-not $manifest.PSObject.Properties['schema'] -or [int]$manifest.schema -ne 1){
            throw 'Manifest schema must be 1.'
        }
        if(-not $manifest.PSObject.Properties['packages']){
            throw 'Manifest packages array is missing.'
        }
        $entries=@($manifest.packages)
        if($entries.Count -eq 0){throw 'Manifest packages array is empty.'}
        $required=New-Object 'System.Collections.Generic.List[object]'
        $apps=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        $frameworkByPath=@{}
        function Add-Requirement($record,[string]$label) {
            $name=[string](Get-ManifestProp $record 'name')
            $arch=[string](Get-ManifestProp $record 'architecture')
            $minimum=[string](Get-ManifestProp $record 'minVersion')
            $version=$null
            if(-not (Test-FrameworkName $name) -or $arch -notin @('x64','x86','neutral') -or -not [version]::TryParse($minimum,[ref]$version)){
                Add-Row 'RequiredFramework' $label 'UNKNOWN' "Require framework name, architecture and minVersion: $name"
                return
            }
            $required.Add([pscustomobject]@{Name=$name;Architecture=$arch;Minimum=$version})
        }
        foreach($entry in $entries){
            $kind=[string](Get-ManifestProp $entry 'kind')
            $name=[string](Get-ManifestProp $entry 'name')
            if($kind -eq 'App'){
                if($name -notin $mainApps -or -not $apps.Add($name)){throw "Invalid or duplicate App declaration: $name"}
                if(-not $entry.PSObject.Properties['dependencies'] -or $entry.dependencies -isnot [array]){
                    Add-Row 'RequiredFramework' $name 'UNKNOWN' 'Explicit dependencies array required (empty only when no dependencies are required).'
                }
            }elseif($kind -eq 'Framework'){
                if(-not (Test-FrameworkName $name)){throw "Invalid declared framework: $name"}
                $relative=[string](Get-ManifestProp $entry 'package')
                if(-not $relative){throw "Framework package path required: $name"}
                $key=($relative -replace '\\','/').ToLowerInvariant()
                if($frameworkByPath.ContainsKey($key)){throw "Duplicate Framework package path: $relative"}
                $frameworkByPath[$key]=$entry
                Add-Requirement $entry $name
            }else{throw "Invalid manifest kind: $kind"}
        }
        foreach($name in $mainApps){
            if(-not $apps.Contains($name)){Add-Row 'Manifest' $name 'UNKNOWN' 'Required app omitted from deployment manifest.'}
        }
        foreach($entry in $entries){
            if([string](Get-ManifestProp $entry 'kind') -ne 'App' -or -not $entry.PSObject.Properties['dependencies']){continue}
            foreach($dep in @($entry.dependencies)){
                if($null -eq $dep){Add-Row 'RequiredFramework' ([string]$entry.name) 'UNKNOWN' 'Null dependency declaration';continue}
                $relative=[string](Get-ManifestProp $dep 'package')
                $key=($relative -replace '\\','/').ToLowerInvariant()
                $declaredName=[string](Get-ManifestProp $dep 'name')
                if($relative -and $frameworkByPath.ContainsKey($key)){
                    $fw=$frameworkByPath[$key]
                    if($declaredName -and $declaredName -ine [string]$fw.name){
                        Add-Row 'RequiredFramework' ([string]$entry.name) 'UNKNOWN' "Conflicting dependency name: $relative"
                        continue
                    }
                    $depArch=[string](Get-ManifestProp $dep 'architecture')
                    $depMin=[string](Get-ManifestProp $dep 'minVersion')
                    if($depArch -or $depMin){
                        Add-Requirement ([pscustomobject]@{name=[string]$fw.name;architecture=$(if($depArch){$depArch}else{Get-ManifestProp $fw 'architecture'});minVersion=$(if($depMin){$depMin}else{Get-ManifestProp $fw 'minVersion'})}) ([string]$entry.name)
                    }else{Add-Requirement $fw ([string]$entry.name)}
                }else{Add-Requirement $dep ([string]$entry.name)}
            }
        }
        foreach($req in @($required.ToArray() | Sort-Object Name,Architecture,Minimum -Unique)){
            $pm=@($provisioned | Where-Object {Test-InventoryRequirement $_ $req.Name $req.Architecture $req.Minimum})
            $status=if($pm.Count -gt 0){'PASS'}else{'MISSING'}
            Add-Row 'RequiredFramework' $req.Name $status ("Architecture={0}; MinimumVersion={1}; MatchingProvisioned={2}" -f $req.Architecture,$req.Minimum,$pm.Count)
        }
        $frameworkValidation='MANIFEST_CHECKED'
    }else{
        Add-Row 'RequiredFramework' 'Dependency manifest' 'NOT_CHECKED' 'Provide -ManifestPath to check required Microsoft framework packages.'
    }
    $hevc=@($provisioned | Where-Object {$_.DisplayName -match 'HEVCVideoExtension'})
    Add-Row 'Policy' 'HEVC (not a required app)' 'INFO' ("Provisioned={0}" -f $hevc.Count)
    if(-not $SkipFeatures){
        try{
            $netfx=Get-WindowsOptionalFeature -Online -FeatureName NetFx3 -ErrorAction Stop
            $status=if($netfx.State -eq 'Enabled'){'PASS'}else{'MISSING'}
            Add-Row 'Feature' 'NetFx3' $status ([string]$netfx.State)
        }catch{Add-Row 'Feature' 'NetFx3' 'ERROR' $_.Exception.Message}
        try{
            $caps=@(Get-WindowsCapability -Online -ErrorAction Stop)
            foreach($prefix in @('Print.Fax.Scan','XPS.Viewer')){
                $matching=@($caps | Where-Object {$_.Name.StartsWith($prefix+'~~~~',[StringComparison]::OrdinalIgnoreCase)})
                if($matching.Count -eq 0){
                    Add-Row 'Feature' $prefix 'MISSING' 'Capability not found'
                }else{
                    $ok=@($matching | Where-Object {$_.State -eq 'Installed'}).Count -gt 0
                    $details=($matching | ForEach-Object {"$($_.Name):$($_.State)"}) -join '; '
                    Add-Row 'Feature' $prefix $(if($ok){'PASS'}else{'MISSING'}) $details
                }
            }
        }catch{Add-Row 'Feature' 'Windows capabilities inventory' 'ERROR' $_.Exception.Message}
    }
    $list=@($rows.ToArray())
    $list | Format-Table Kind,Name,Status,Details -AutoSize | Out-Host
    $fail=@($list | Where-Object {$_.Status -in @('MISSING','ERROR','UNKNOWN')}).Count
    $appPass=@($list | Where-Object {$_.Kind -eq 'App' -and $_.Status -eq 'PASS'}).Count
    $result=[ordered]@{
        Timestamp=(Get-Date).ToString('o')
        ExpectedApps=17
        ProvisionedApps=$appPass
        FrameworkNamesDetected=$frameworkNames.Count
        FrameworkValidation=$frameworkValidation
        RequiredFailures=$fail
        Rows=$list
        Warning='App presence does not prove launch, all dependencies, new-user enrollment or AC-3 playback.'
    }
    if($CsvPath){
        $lines=@($list | ConvertTo-Csv -NoTypeInformation)
        Save-Utf8 $CsvPath ($lines -join ([Environment]::NewLine))
    }
    if($JsonPath){
        Save-Utf8 $JsonPath (ConvertTo-Json -InputObject $result -Depth 7)
    }
    if($fail -gt 0){
        Write-Host ("FAIL: main apps {0}/17; required failures={1}" -f $appPass,$fail) -ForegroundColor Red
        exit 1
    }
    if($frameworkValidation -eq 'NOT_CHECKED'){
        Write-Warning 'PARTIAL: all 17 App provisioning checks passed; required framework validation NOT CHECKED. Re-run with -ManifestPath.'
        exit 3
    }
    Write-Host 'PASS: 17/17 provisioned apps and all manifest-declared required frameworks.' -ForegroundColor Green
    Write-Warning 'Still verify package dependencies on a NEW USER, GUI launch, Sysprep and Windows Update separately.'
    exit 0
}catch{
    Write-Host ("ERROR: " + $_.Exception.Message) -ForegroundColor Red
    exit 2
}
