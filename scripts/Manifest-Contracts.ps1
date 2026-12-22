# Shared read-only contracts for provisioning and verification. No DISM calls.
function Get-ManifestProp($obj,[string]$name) {
    if($null -ne $obj -and $obj.PSObject.Properties[$name]) { return $obj.$name }
    return $null
}
function Test-LicenseFreeFlag($value) {
    if($null -eq $value){return $false}
    if($value -isnot [bool]){throw 'licenseNotRequired must be a JSON boolean.'}
    return $value
}
function Test-FrameworkName([string]$name) {
    return $name -match '^Microsoft\.(NET\.Native\.(Framework|Runtime)\.|UI\.Xaml\.|VCLibs\.|WindowsAppRuntime\.)'
}
function Get-PackageIdentity([string]$path) {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip=[IO.Compression.ZipFile]::OpenRead($path)
    try{
        $bundle=[IO.Path]::GetExtension($path) -in @('.appxbundle','.msixbundle')
        $manifestName=if($bundle){'AppxMetadata/AppxBundleManifest.xml'}else{'AppxManifest.xml'}
        $entries=@($zip.Entries | Where-Object {$_.FullName -ieq $manifestName})
        if($entries.Count -ne 1){throw "Missing or duplicate package identity manifest: $path"}
        $settings=New-Object System.Xml.XmlReaderSettings
        $settings.DtdProcessing=[System.Xml.DtdProcessing]::Prohibit
        $settings.XmlResolver=$null
        $settings.MaxCharactersInDocument=4000000
        $stream=$entries[0].Open()
        try{
            $reader=[Xml.XmlReader]::Create($stream,$settings)
            try{$doc=New-Object Xml.XmlDocument;$doc.XmlResolver=$null;$doc.Load($reader)}
            finally{$reader.Dispose()}
        }finally{$stream.Dispose()}
        $id=$doc.DocumentElement.SelectSingleNode("*[local-name()='Identity']")
        if($null -eq $id){throw "Missing Identity: $path"}
        $name=$id.GetAttribute('Name')
        $publisher=$id.GetAttribute('Publisher')
        $ver=[version]$id.GetAttribute('Version')
        if(-not $name -or -not $publisher){throw "Incomplete Identity: $path"}
        $arch=if($bundle){'bundle'}else{$id.GetAttribute('ProcessorArchitecture').ToLowerInvariant()}
        if($bundle){
            $usable=@($doc.DocumentElement.SelectNodes("*[local-name()='Packages']/*[local-name()='Package']") | Where-Object {
                $_.GetAttribute('Architecture') -in @('x64','x86','neutral')
            })
            if($usable.Count -eq 0){throw "No x64-compatible bundle payload: $path"}
        }elseif($arch -notin @('x64','x86','neutral')){throw "Unsupported package architecture: $arch"}
        [pscustomobject]@{Name=$name;Publisher=$publisher;Version=$ver;Architecture=$arch}
    }finally{$zip.Dispose()}
}
function Assert-PackageIdentity([string]$path,[string]$name,[string]$kind) {
    $id=Get-PackageIdentity $path
    if($id.Name -ine $name){throw "Internal package identity mismatch: $name vs $($id.Name)"}
    if($kind -eq 'Framework' -and -not (Test-FrameworkName $id.Name)){throw "Disallowed dependency identity: $($id.Name)"}
    return $id
}
function Assert-PackageRequirement($record,$id) {
    $arch=Get-ManifestProp $record 'architecture'
    if($null -ne $arch -and ($arch -isnot [string] -or $arch -notin @('x64','x86','neutral','bundle') -or $id.Architecture -ine $arch)){
        throw "Package architecture does not match manifest: $($id.Name)"
    }
    $min=Get-ManifestProp $record 'minVersion'
    if($null -ne $min -and ($min -isnot [string] -or $id.Version -lt [version]$min)){throw "Package version below manifest requirement: $($id.Name)"}
}

function Convert-InventoryArchitecture($value) {
    switch -Regex ([string]$value) {
        '^(0|x86)$' {return 'x86'}
        '^(9|x64|amd64)$' {return 'x64'}
        '^(11|neutral)$' {return 'neutral'}
        '^(12|arm64)$' {return 'arm64'}
        default {return 'unknown'}
    }
}
function Test-InventoryRequirement($item,[string]$name,[string]$architecture,[version]$minimum) {
    if([string]$item.DisplayName -ine $name){return $false}
    if($architecture -ne 'bundle' -and (Convert-InventoryArchitecture $item.Architecture) -ine $architecture){return $false}
    try{return [version]$item.Version -ge $minimum}catch{return $false}
}
