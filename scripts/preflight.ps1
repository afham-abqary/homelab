param(
    [string[]]$Namespace,
    [string]$ValuesFile = (Join-Path $PSScriptRoot '..\preflight.env'),
    [string]$ManifestDir = (Join-Path $PSScriptRoot '..\kubernetes'),
    [string[]]$Skip = @('tests')
)

$placeholder = '\$\{([A-Z][A-Z0-9_]*)\}'
$utf8 = New-Object System.Text.UTF8Encoding($false)

if (-not (Get-Command diff -CommandType Application -ErrorAction SilentlyContinue)) {
    $gitDiff = 'C:\Program Files\Git\usr\bin'
    if (Test-Path (Join-Path $gitDiff 'diff.exe')) { $env:PATH = "$gitDiff;$env:PATH" }
    else { Write-Error 'kubectl diff needs a diff program; install Git for Windows'; exit 2 }
}

$flux = (Get-Command flux -CommandType Application -ErrorAction SilentlyContinue).Source
if (-not $flux -and (Test-Path "$env:USERPROFILE\tools\flux\flux.exe")) { $flux = "$env:USERPROFILE\tools\flux\flux.exe" }

$context = kubectl config current-context 2>$null
if ($LASTEXITCODE -ne 0) { Write-Error 'kubectl has no current context'; exit 2 }
Write-Host "Cluster context: $context"

$values = @{}
if (Test-Path $ValuesFile) {
    foreach ($line in Get-Content $ValuesFile) {
        $t = $line.Trim()
        if ($t -eq '' -or $t.StartsWith('#') -or -not $t.Contains('=')) { continue }
        $k, $v = $t.Split('=', 2)
        $values[$k.Trim()] = $v.Trim().Trim('"').Trim("'")
    }
}

if ($Namespace) { $dirs = $Namespace | ForEach-Object { Get-Item (Join-Path $ManifestDir $_) } }
else { $dirs = Get-ChildItem $ManifestDir -Directory | Where-Object { $Skip -notcontains $_.Name } }

$results = @()
foreach ($dir in $dirs) {
    $name = $dir.Name
    Write-Host ""
    Write-Host "=== $name" -ForegroundColor Cyan

    kubectl get namespace $name -o name 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "namespace not in the cluster yet: skipped (new namespaces are checked by the kind job in CI)" -ForegroundColor DarkGray
        $results += [pscustomobject]@{ Namespace = $name; DryRun = '-'; Diff = '-'; Result = 'SKIP' }
        continue
    }

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("preflight-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $tmp | Out-Null
    $missing = @()
    foreach ($f in Get-ChildItem $dir.FullName -File | Where-Object { $_.Extension -in '.yaml', '.yml' }) {
        $text = [IO.File]::ReadAllText($f.FullName)
        foreach ($m in [regex]::Matches($text, $placeholder)) {
            if (-not $values.ContainsKey($m.Groups[1].Value)) { $missing += $m.Groups[1].Value }
        }
        $text = [regex]::Replace($text, $placeholder, { param($m) if ($values.ContainsKey($m.Groups[1].Value)) { $values[$m.Groups[1].Value] } else { $m.Value } })
        [IO.File]::WriteAllText((Join-Path $tmp $f.Name), $text, $utf8)
    }
    if ($missing) {
        Write-Host ("missing values in {0}: {1}" -f $ValuesFile, (($missing | Sort-Object -Unique) -join ', ')) -ForegroundColor Red
        $results += [pscustomobject]@{ Namespace = $name; DryRun = '-'; Diff = '-'; Result = 'FAIL' }
        Remove-Item -Recurse -Force $tmp
        continue
    }

    $dry = kubectl apply --dry-run=server -f $tmp 2>&1
    $dryOk = ($LASTEXITCODE -eq 0)
    $psa = @($dry | Where-Object { "$_" -match 'would violate PodSecurity' })
    if ($dryOk -and $psa.Count -eq 0) { Write-Host "dry-run: the cluster accepts all objects" -ForegroundColor Green }
    elseif ($dryOk) {
        $dryOk = $false
        Write-Host "dry-run: accepted, but its pods would be REJECTED by Pod Security:" -ForegroundColor Red
        $psa | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    }
    else {
        Write-Host "dry-run: REJECTED" -ForegroundColor Red
        $dry | Where-Object { "$_" -match 'error|invalid|forbidden|denied|PodSecurity' } | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    }

    $diffOut = kubectl diff -f $tmp 2>&1
    $diffCode = $LASTEXITCODE
    if ($diffCode -eq 0) { $diffState = 'none'; Write-Host "diff: live cluster already matches git" -ForegroundColor Green }
    elseif ($diffCode -eq 1) {
        $changed = $diffOut | Where-Object { "$_" -match '^diff ' } | ForEach-Object { ("$_" -split '[\\/]')[-1].Trim('"') } | Sort-Object -Unique
        $diffState = "$(@($changed).Count) object(s)"
        Write-Host "diff: these objects would change:" -ForegroundColor Yellow
        $changed | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
        $diffOut | Where-Object { "$_" -match '^[+-]\s' -and "$_" -notmatch '^[+-]\s+generation:' } | ForEach-Object {
            if ("$_".StartsWith('+')) { Write-Host "  $_" -ForegroundColor Green } else { Write-Host "  $_" -ForegroundColor Red }
        }
    }
    else {
        $diffState = 'error'
        Write-Host "diff: FAILED" -ForegroundColor Red
        $diffOut | Select-Object -First 5 | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    }

    $pruneState = '-'
    if ($flux) {
        kubectl -n flux-system get kustomization $name -o name 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $fluxOut = & $flux diff kustomization $name --path $tmp 2>&1 | ForEach-Object { "$_" }
            $deleted = @($fluxOut | Where-Object { $_ -match 'deleted' })
            if ($deleted.Count -gt 0) {
                $pruneState = "$($deleted.Count) deletion(s)"
                Write-Host "flux diff: Flux would DELETE these objects (prune):" -ForegroundColor Yellow
                $deleted | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
            }
            elseif ($fluxOut | Where-Object { $_ -match '✗|error' }) {
                $pruneState = 'error'
                Write-Host "flux diff: FAILED" -ForegroundColor Red
                $fluxOut | Select-Object -First 5 | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
            }
            else { $pruneState = 'none'; Write-Host "flux diff: no objects would be deleted" -ForegroundColor Green }
        }
    }

    if (-not $dryOk -or $diffState -eq 'error' -or $pruneState -eq 'error') { $result = 'FAIL' }
    elseif ($diffState -eq 'none' -and $pruneState -in '-', 'none') { $result = 'OK' }
    else { $result = 'REVIEW' }
    $results += [pscustomobject]@{ Namespace = $name; DryRun = $(if ($dryOk) { 'accepted' } else { 'rejected' }); Diff = $diffState; Prune = $pruneState; Result = $result }
    Remove-Item -Recurse -Force $tmp
}

Write-Host ""
$results | Format-Table -AutoSize | Out-String | Write-Host
if ($results | Where-Object Result -eq 'FAIL') { Write-Host 'PREFLIGHT FAILED' -ForegroundColor Red; exit 1 }
if ($results | Where-Object Result -eq 'REVIEW') { Write-Host 'PREFLIGHT PASSED: read the changes above before merging' -ForegroundColor Yellow; exit 0 }
Write-Host 'PREFLIGHT PASSED: nothing would change' -ForegroundColor Green
exit 0
