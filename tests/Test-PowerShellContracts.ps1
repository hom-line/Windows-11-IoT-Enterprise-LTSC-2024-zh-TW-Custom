$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$root=Split-Path $PSScriptRoot -Parent
. (Join-Path $root 'scripts/Manifest-Contracts.ps1')
$count=0
function Assert-True([bool]$condition,[string]$label){
    if(-not $condition){throw "FAIL: $label"}
    $script:count++
    Write-Host "PASS: $label"
}
function Assert-Throws([scriptblock]$command,[string]$label){
    $failed=$false
    try{& $command | Out-Null}catch{$failed=$true}
    Assert-True $failed $label
}
foreach($file in Get-ChildItem (Join-Path $root 'scripts') -Filter '*.ps1'){
    $tokens=$null;$errors=$null
    $ast=[System.Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$errors)
    Assert-True ($errors.Count -eq 0) ("parse " + $file.Name + ": " + (($errors | ForEach-Object {$_.Message}) -join '; '))
    if($file.Name -like 'Verify-*'){
        $mutations=@($ast.FindAll({param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -match '^(Add-Appx|Remove-Appx|Set-ItemProperty|Enable-Windows|Disable-Windows|Add-WindowsCapability|Remove-WindowsCapability)'},$true))
        Assert-True ($mutations.Count -eq 0) ("read-only " + $file.Name)
    }
}
Assert-True ((Test-LicenseFreeFlag $true) -eq $true) 'literal true'
Assert-True ((Test-LicenseFreeFlag $false) -eq $false) 'literal false'
Assert-True ((Test-LicenseFreeFlag $null) -eq $false) 'missing flag false'
Assert-Throws {Test-LicenseFreeFlag 'false'} 'string false rejected'
Assert-Throws {Test-LicenseFreeFlag 1} 'numeric true rejected'
Assert-True ((Convert-InventoryArchitecture 9) -eq 'x64') 'numeric x64'
Assert-True ((Convert-InventoryArchitecture 0) -eq 'x86') 'numeric x86'
Assert-True ((Convert-InventoryArchitecture 'ARM64') -eq 'arm64') 'native ARM64 distinct'
Assert-True ((Convert-InventoryArchitecture 'bogus') -eq 'unknown') 'unknown architecture'
$pkg=[pscustomobject]@{DisplayName='Microsoft.VCLibs.140.00';Architecture=9;Version='14.0.30000.0'}
Assert-True (Test-InventoryRequirement $pkg 'Microsoft.VCLibs.140.00' 'x64' ([version]'14.0.20000.0')) 'correct variant'
Assert-True (-not (Test-InventoryRequirement $pkg 'Microsoft.VCLibs.140.00' 'x86' ([version]'14.0.20000.0'))) 'wrong variant'
Assert-True (-not (Test-InventoryRequirement $pkg 'Microsoft.VCLibs.140.00' 'x64' ([version]'14.0.40000.0'))) 'old version'
Assert-True (-not (Test-InventoryRequirement $pkg 'Microsoft.UI.Xaml.2.8' 'x64' ([version]'1.0'))) 'wrong identity'
$folder=Join-Path ([IO.Path]::GetTempPath()) ('win11-contract-'+[guid]::NewGuid())
New-Item -ItemType Directory -Path $folder | Out-Null
try{
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $path=Join-Path $folder 'synthetic.appx'
    $archive=[IO.Compression.ZipFile]::Open($path,[IO.Compression.ZipArchiveMode]::Create)
    try{
        $entry=$archive.CreateEntry('AppxManifest.xml')
        $writer=New-Object IO.StreamWriter($entry.Open())
        try{$writer.Write('<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"><Identity Name="Microsoft.VCLibs.140.00" Publisher="CN=Fixture" Version="14.0.30000.0" ProcessorArchitecture="x64"/></Package>')}finally{$writer.Dispose()}
    }finally{$archive.Dispose()}
    $id=Assert-PackageIdentity $path 'Microsoft.VCLibs.140.00' 'Framework'
    Assert-True ($id.Architecture -eq 'x64' -and $id.Version -eq [version]'14.0.30000.0') 'synthetic internal identity read'
    Assert-Throws {Assert-PackageIdentity $path 'Microsoft.UI.Xaml.2.8' 'Framework'} 'renamed package identity rejected'
    Assert-Throws {Assert-PackageRequirement ([pscustomobject]@{architecture='x86'}) $id} 'declared architecture mismatch'
    Assert-Throws {Assert-PackageRequirement ([pscustomobject]@{minVersion='14.0.40000.0'}) $id} 'declared minimum mismatch'
}finally{Remove-Item -LiteralPath $folder -Recurse -Force}
Write-Host "NON_DEPLOYMENT_TESTS_PASS=$count"
