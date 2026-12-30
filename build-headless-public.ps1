param([Parameter(Mandatory)][string]$Patch,[Parameter(Mandatory)][string]$ReviewedManifest)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$true
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') { throw 'Hosted Windows Actions only; never run on target host' }
$commit='53a47b6bc15e792987bf7a11262d2a12187ce223'
$target='x86_64-pc-windows-msvc'
$toolchain="1.91.1-$target"
function Assert-Hash([string]$Path,[string]$Expected) {
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $Expected.ToLowerInvariant()) { throw "SHA256 mismatch: $Path" }
}
function Assert-Capacity([int]$DiskGiB,[string]$Stage) {
    $free=(Get-Item -LiteralPath $env:RUNNER_TEMP).PSDrive.Free
    $os=Get-CimInstance Win32_OperatingSystem
    if ($free -lt ($DiskGiB*1GB) -or $os.TotalVisibleMemorySize -lt (12GB/1KB) -or $os.FreePhysicalMemory -lt (6GB/1KB)) { throw "Insufficient standard runner capacity at $Stage (no upgrade/retry)" }
}
Assert-Capacity 12 'initial'
Assert-Hash $Patch 'd14bd04f8d8232be24bebb2a9e096a007a3c100701c67295a127440759eeab8f'
Assert-Hash $ReviewedManifest '69e3de35679858bee511876aea7d0129de8b2d66a1137ef6d0fcf2f201e2e76e'
$review=Get-Content -LiteralPath $ReviewedManifest -Raw | ConvertFrom-Json -AsHashtable
if ($review.commit -ne $commit -or $review.paths.Count -ne 3) { throw 'Review mismatch' }
$src=Join-Path $env:RUNNER_TEMP 'magnitude-public-upstream'
$out=Join-Path $env:RUNNER_TEMP 'magnitude-evidence'
if ((Test-Path -LiteralPath $src) -or (Test-Path -LiteralPath $out)) { throw 'Expected fresh runner paths' }
New-Item -ItemType Directory -Path $src,$out | Out-Null
git -C $src init -q
git -C $src config core.autocrlf false
git -C $src remote add origin https://github.com/magnitudedev/magnitude.git
git -C $src fetch --depth 1 origin $commit
git -C $src checkout --detach FETCH_HEAD
if ((git -C $src rev-parse HEAD).Trim() -ne $commit) { throw 'Upstream mismatch' }
foreach ($path in $review.source_pins.Keys) {
    if ((git -C $src rev-parse "HEAD:$path").Trim() -ne $review.source_pins[$path]) { throw "Pinned upstream blob mismatch: $path" }
}
foreach ($path in $review.paths.Keys) {
    if ((git -C $src rev-parse "HEAD:$path").Trim() -ne $review.paths[$path].git_blob) { throw "Base blob mismatch: $path" }
    Assert-Hash (Join-Path $src $path) $review.paths[$path].before_sha256
}
git -C $src apply --check -- $Patch
git -C $src apply -- $Patch
$changed=@(git -C $src diff --name-only)
if (@(Compare-Object @($review.paths.Keys|Sort-Object) @($changed|Sort-Object)).Count -ne 0) { throw 'Unexpected source changes' }
foreach ($path in $review.paths.Keys) { Assert-Hash (Join-Path $src $path) $review.paths[$path].after_sha256 }
$lock=Join-Path $src 'inference/Cargo.lock'
$lockHash=(Get-FileHash -LiteralPath $lock).Hash
$vswhere=Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs=(& $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Select-Object -First 1)
if (-not $vs) { throw 'MSVC x64 tools absent' }
$vcvars=Join-Path $vs 'VC/Auxiliary/Build/vcvars64.bat'
# Pass cmd's command line directly; PowerShell native argument quoting differs by version.
$vcStart=[Diagnostics.ProcessStartInfo]::new()
$vcStart.FileName=Join-Path $env:SystemRoot 'System32/cmd.exe'
$vcStart.Arguments='/d /s /c ""%MAGNITUDE_VCVARS64%" && set"'
$vcStart.Environment['MAGNITUDE_VCVARS64']=$vcvars
$vcStart.UseShellExecute=$false
$vcStart.RedirectStandardOutput=$true
$vcProcess=[Diagnostics.Process]::Start($vcStart)
try {
    $vcOutput=$vcProcess.StandardOutput.ReadToEnd()
    $vcProcess.WaitForExit()
    if ($vcProcess.ExitCode -ne 0) { throw "vcvars64 failed (exit $($vcProcess.ExitCode))" }
} finally { $vcProcess.Dispose() }
$vcOutput -split '\r?\n' | ForEach-Object {
    if ($_ -match '^([^=]+)=(.*)$' -and $Matches[1] -ne 'MAGNITUDE_VCVARS64') { [Environment]::SetEnvironmentVariable($Matches[1],$Matches[2],'Process') }
}
foreach ($cmd in @('cl.exe','link.exe','dumpbin.exe','cmake','ninja','rustup')) { Get-Command $cmd -ErrorAction Stop | Out-Null }
if (-not $env:WindowsSdkDir -or -not (Test-Path -LiteralPath $env:WindowsSdkDir)) { throw 'Windows SDK absent' }
@("upstream=$commit","recipe=$env:GITHUB_SHA","run=$env:GITHUB_RUN_ID","image=$env:ImageOS $env:ImageVersion","MSVC=$env:VCToolsVersion","SDK=$env:WindowsSDKVersion","lock_sha256=$lockHash") | Set-Content -LiteralPath (Join-Path $out 'provenance.txt') -Encoding utf8
cmake --version | Add-Content -LiteralPath (Join-Path $out 'provenance.txt')
ninja --version | Add-Content -LiteralPath (Join-Path $out 'provenance.txt')
$env:CARGO_HOME=Join-Path $env:RUNNER_TEMP 'magnitude-cargo-home'
$env:CARGO_TARGET_DIR=Join-Path $env:RUNNER_TEMP 'magnitude-target'
$env:CARGO_BUILD_JOBS='2'
rustup toolchain install $toolchain --profile minimal
rustc "+$toolchain" -Vv | Add-Content -LiteralPath (Join-Path $out 'provenance.txt')
cargo "+$toolchain" -V | Add-Content -LiteralPath (Join-Path $out 'provenance.txt')
Push-Location (Join-Path $src 'inference')
try {
    cargo "+$toolchain" fetch --locked --target $target
    Assert-Capacity 8 'after locked dependency fetch'
    $env:CARGO_NET_OFFLINE='true'
    cargo "+$toolchain" metadata --locked --offline --format-version 1 --filter-platform $target | Set-Content -LiteralPath (Join-Path $out 'cargo-metadata.json') -Encoding utf8
    $testLog=Join-Path $out 'source-tests.txt'
    cargo "+$toolchain" test --release --locked --offline -p magnitude-engine-cli --bin magnitude-engine --target $target offline_benchmark_tests 2>&1 | Tee-Object -FilePath $testLog
    if (-not (Select-String -LiteralPath $testLog -Pattern 'test result: ok\. [1-9][0-9]* passed; 0 failed')) { throw 'Missing nonempty successful reviewed test run' }
    Assert-Capacity 2 'before final incremental link'
    cargo "+$toolchain" build --release --locked --offline -p magnitude-engine-cli --bin magnitude-engine --target $target
} finally { Pop-Location }
Assert-Hash $lock $lockHash
foreach ($path in $review.paths.Keys) { Assert-Hash (Join-Path $src $path) $review.paths[$path].after_sha256 }
$changed=@(git -C $src diff --name-only)
if (@(Compare-Object @($review.paths.Keys|Sort-Object) @($changed|Sort-Object)).Count -ne 0) { throw 'Build modified tracked source' }
$exe=Join-Path $env:CARGO_TARGET_DIR "$target/release/magnitude-engine.exe"
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Expected executable absent' }
$headers=@(dumpbin /nologo /headers $exe)
$headers | Set-Content -LiteralPath (Join-Path $out 'pe-headers.txt')
if (-not ($headers -match '8664 machine \(x64\)')) { throw 'Not x64 PE' }
# Inspect regular and delay import tables, recursively for known system/runtime DLLs.
# Never grab local DLLs opportunistically or ship any system DLL/driver.
$system=Join-Path $env:SystemRoot 'System32'
$queue=[System.Collections.Generic.Queue[string]]::new()
$queue.Enqueue($exe)
$seen=[System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$rows=[System.Collections.Generic.List[object]]::new()
$imports=Join-Path $out 'pe-imports.txt'
while ($queue.Count) {
    $image=$queue.Dequeue()
    if (-not $seen.Add($image)) { continue }
    if ($seen.Count -gt 300) { throw 'Unbounded PE closure' }
    $lines=@(dumpbin /nologo /dependents $image)
    @("IMAGE $([IO.Path]::GetFileName($image))")+$lines | Add-Content -LiteralPath $imports
    $dllNames=@($lines | ForEach-Object { if ($_ -match '^\s+([A-Za-z0-9_.-]+\.dll)\s*$') { $Matches[1] } } | Sort-Object -Unique)
    if ($image -eq $exe -and $dllNames.Count -eq 0) { throw 'No executable imports parsed' }
    foreach ($dll in $dllNames) {
        if ($dll -match '^(api-ms-win-|ext-ms-win-)') {
            $rows.Add([pscustomobject]@{Parent=[IO.Path]::GetFileName($image);DLL=$dll;Kind='OS API-set contract';SHA256=$null})
            continue
        }
        $resolved=Join-Path $system $dll
        if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) { throw "Unresolved static import $dll; no artifact" }
        $sig=Get-AuthenticodeSignature -LiteralPath $resolved
        if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') { throw "Non-Microsoft/untrusted dependency: $dll; explicit closure review required" }
        $kind=if ($dll -match '^(vcruntime|msvcp|concrt)') {'Microsoft VC runtime: verify on target host'} else {'Windows system: verify on target host'}
        $rows.Add([pscustomobject]@{Parent=[IO.Path]::GetFileName($image);DLL=$dll;Kind=$kind;SHA256=(Get-FileHash -LiteralPath $resolved).Hash})
        $queue.Enqueue($resolved)
    }
}
$rows | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $out 'pe-closure.json') -Encoding utf8
@('Static PE closure only; runtime dynamic-load closure is NOT proven.','Vulkan loader (vulkan-1.dll), Intel ICD/driver and VC runtime must be validated on the target host via trusted owner before image admission.','Cargo offline does not enforce OS egress isolation; no private data/model provided.','Candidate is not vendor signed and is not approved to run; no model/game/benchmark executed.') | Set-Content -LiteralPath (Join-Path $out 'LIMITS.txt') -Encoding utf8
Copy-Item -LiteralPath $exe -Destination (Join-Path $out 'magnitude-engine.exe')
Copy-Item -LiteralPath (Join-Path $src 'LICENSE') -Destination (Join-Path $out 'LICENSE')
Copy-Item -LiteralPath $lock -Destination (Join-Path $out 'Cargo.lock')
Copy-Item -LiteralPath $ReviewedManifest -Destination (Join-Path $out 'public-review.json')
Get-ChildItem -LiteralPath $out -File | Sort-Object Name | ForEach-Object { "$((Get-FileHash -LiteralPath $_.FullName).Hash.ToLowerInvariant())  $($_.Name)" } | Set-Content -LiteralPath (Join-Path $out 'SHA256SUMS.txt') -Encoding utf8
