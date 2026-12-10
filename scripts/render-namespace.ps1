param(
    [Parameter(Mandatory)] [string] $ValuesFile,
    [Parameter(Mandatory)] [string] $OutDir,
    [string] $TemplateDir = (Join-Path $PSScriptRoot '..\templates\namespace'),
    [string[]] $Only
)
$ErrorActionPreference = 'Stop'
$values = @{}
foreach ($line in Get-Content $ValuesFile) {
    if ($line -match '^\s*$' -or $line -match '^\s*#') { continue }
    $k, $v = $line -split '=', 2
    $values[$k.Trim()] = $v.Trim().Trim('"')
}
if (Test-Path $OutDir) { throw "Output folder already exists: $OutDir" }
New-Item -ItemType Directory -Path $OutDir | Out-Null
$files = Get-ChildItem $TemplateDir -Filter *.yaml | Sort-Object Name
if ($Only) { $files = $files | Where-Object { $n = $_.Name; $Only | Where-Object { $n -like "$_*" } } }
foreach ($f in $files) {
    $text = [IO.File]::ReadAllText($f.FullName)
    foreach ($k in $values.Keys) { $text = $text.Replace('${' + $k + '}', $values[$k]) }
    $left = [regex]::Matches($text, '\$\{[A-Z_]+\}') | ForEach-Object Value | Sort-Object -Unique
    if ($left) { throw "$($f.Name): no value for $($left -join ', ')" }
    [IO.File]::WriteAllText((Join-Path $OutDir $f.Name), $text, (New-Object Text.UTF8Encoding $false))
    Write-Host "rendered $($f.Name)"
}
