<# 
.SYNOPSIS
Build the V7 CN EasyFace project and save an independent fixed-ID .face.
.DESCRIPTION
Requires EasyFace Gen2 v4.51 installed locally. The compiler's -b argument
does not reliably set the ID in this observed package format. This script
checks the freshly built file, updates the known ASCII ID field, verifies
the changed bytes, and writes a separate output file without editing the
raw compiler output. It does not install the package on the watch.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [string]$Compiler,

    [ValidatePattern('^[0-9]{1,10}$')]
    [string]$ExpectedCompilerId = "167210065",

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$FixedId = "1478179942"
$Root = Split-Path -Parent $PSScriptRoot
$Project = (Resolve-Path (Join-Path $Root "RecorderUniversal.fprj")).Path
$Compiler = (Resolve-Path -LiteralPath $Compiler).Path
if (-not (Test-Path -LiteralPath $Compiler -PathType Leaf)) {
    throw "Compiler.exe not found."
}
$Dist = Join-Path $Root "dist"
$Dest = Join-Path $Dist "S3_Recorder_V7_FixedID.face"
if ((Test-Path -LiteralPath $Dest) -and -not $Force) {
    throw "Output exists. Back it up, remove it, or rerun with -Force."
}
$Build = Join-Path (Join-Path $Root "build") ([Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $Build -Force | Out-Null
$RawName = "S3_Recorder_V7.face"
$Raw = Join-Path $Build $RawName
& $Compiler -b $Project $Build $RawName $FixedId
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $Raw -PathType Leaf)) {
    throw "EasyFace build failed or no new .face was produced."
}
$original = [System.IO.File]::ReadAllBytes($Raw)
if ($original.Length -lt 168 -or [BitConverter]::ToString($original,0,4) -ne "5A-A5-34-12") {
    throw "Unsupported .face header. Original output retained: $Raw"
}
$Offset = 40
$FieldLength = 18
$field = [System.Text.Encoding]::ASCII.GetString($original,$Offset,$FieldLength)
$oldId = $field.TrimEnd([char]0)
if ($oldId -notmatch '^[0-9]{1,10}$' -or $field -ne $oldId.PadRight($FieldLength,[char]0)) {
    throw "Unexpected ID field encoding. Original output retained: $Raw"
}
if ($oldId -ne $ExpectedCompilerId -and $oldId -ne $FixedId) {
    throw "Unexpected compiler ID '$oldId'. Verify this ID in the raw file before using -ExpectedCompilerId. Raw: $Raw"
}
[byte[]]$patched = $original.Clone()
[Array]::Clear($patched,$Offset,$FieldLength)
$idBytes = [System.Text.Encoding]::ASCII.GetBytes($FixedId)
[Array]::Copy($idBytes,0,$patched,$Offset,$idBytes.Length)
for ($i=0; $i -lt $original.Length; $i++) {
    if (($i -lt $Offset -or $i -ge ($Offset+$FieldLength)) -and $patched[$i] -ne $original[$i]) {
        throw "Unexpected byte change outside ID field."
    }
}
New-Item -ItemType Directory -Path $Dist -Force | Out-Null
[System.IO.File]::WriteAllBytes($Dest,$patched)
$check = [System.IO.File]::ReadAllBytes($Dest)
$checkId = [System.Text.Encoding]::ASCII.GetString($check,$Offset,$FieldLength).TrimEnd([char]0)
if ($check.Length -ne $original.Length -or $checkId -ne $FixedId) {
    throw "Read-back verification failed. Do not install the output."
}
if ([Convert]::ToBase64String($check) -cne [Convert]::ToBase64String($patched)) {
    throw "Read-back bytes differ. Do not install the output."
}
Write-Host "Original compiler ID : $oldId"
Write-Host "Fixed release ID     : $checkId"
Write-Host "Raw compiler output  : $Raw"
Write-Host "Verified output      : $Dest"
Write-Host "Header check only; installation and real-device validation are still required."
Get-FileHash -LiteralPath $Dest -Algorithm SHA256
