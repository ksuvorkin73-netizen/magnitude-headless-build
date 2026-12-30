param([switch]$ApprovedSdkLicense)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$true
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') { throw 'Hosted Windows Actions only; never run on target host' }
$upstream='1579b02545274244eb159d204218d8dfab37baf0'
$port='82695989d15dcdacbbb5affe2db4de67a5612c1f'
$sdkVersion='1.4.370.0'
$sdkSha='05b984f7279c82b5e4cee9db326ade1f759230fa07a37f5f1f486f158f3a4102'
$patches=[ordered]@{
    'patches/llama.cpp-neutrino2.patch'='805421839839b922ebeca39f23c8af2594d54c4e'
    'patches/opt-1-merged-ops.patch'='27236f12403cad4f9ed4f73b02b60b78094fd1c6'
    'patches/opt-2-expert-shader.patch'='6cd49cee01df2b16b535ffaf0cd75c3083ac70b9'
    'patches/opt-3-native-bits.patch'='352fcae75b3d286ea43bf612ef9dabd915b4c6a7'
    'patches/opt-4-merged-bias.patch'='011d9eb752a31c20b9a8d51a79cfd9e465bd871d'
    'patches/opt-5-decoder.patch'='a97c05a664d17248e26bbe26818588f561c234ee'
    'patches/opt-6-control-gates.patch'='eb686da3d8a1bd9cbc2e7041359127ae1dee5e36'
    'patches/opt-7-parallel-attention.patch'='792e4ab380878df54a3b9d3a991f404c851cbc38'
    'patches/opt-8-cache-lines.patch'='c7164a1cce1776060a235396daeb6619d05b2256'
    'patches/opt-9-submissions.patch'='a590b7e450fa14b51d7679973f4141cbe701e2d3'
    'patches/opt-10-small-batches.patch'='31e57bd1fc8e55ab1dc7a12f80a6ebc5acf4f6f0'
    'patches/opt-11-split-tiles.patch'='208af91194ff40cb667bdeda150cbed189a59b53'
    'patches/opt-12-fewer-waits.patch'='35ffef791624e8c4f8786275a961ee28388d3cca'
    'patches/emulated-dot-product.patch'='4d2c73f61435e2657301e8a416f0f44f7a26c6b0'
    'patches/draft-head.patch'='becec4d589956d51ddf9c76cf37fdcb5ff52cbed'
}
$upstreamPins=@{
    'CMakeLists.txt'='c461e14230d1aef5f8e88bf8c56d5306cd2d7ebc'
    'ggml/CMakeLists.txt'='ff567c020e412c093d9d7cb1e26545c9a6460411'
    'ggml/src/ggml-vulkan/CMakeLists.txt'='d8fa6ef409bbd5b4eef71ad599d1ec128d434d74'
    'ggml/src/ggml-vulkan/vulkan-shaders/vulkan-shaders-gen.cpp'='a905b7c87dda77cb603287eb54e7ff7d7850647c'
    'tools/server/CMakeLists.txt'='9f9393f983846cc02d5c59fcf14f8de6358efb5c'
    'ui/apps/chat/CMakeLists.txt'='ed76c1798374a2053c5de48063380bfa69298ca7'
    'common/CMakeLists.txt'='c454f6bb3c60ea339b2f8f5ed2177056691eae2a'
    'vendor/CMakeLists.txt'='4479dafcad0c1ccd59061b42c8bcbaa2c3ca72c7'
    'tests/test-backend-ops.cpp'='520f3147080ef4358fe879f66d7e3e9cb0080613'
    'LICENSE'='e7dca554bcb802f98408383a864404e3aa4eacca'
}
function Assert-Capacity([int]$DiskGiB,[string]$Stage) {
    $free=(Get-Item -LiteralPath $env:RUNNER_TEMP).PSDrive.Free
    $os=Get-CimInstance Win32_OperatingSystem
    if ($free -lt ($DiskGiB*1GB) -or $os.TotalVisibleMemorySize -lt (12GB/1KB) -or $os.FreePhysicalMemory -lt (6GB/1KB)) { throw "Insufficient standard runner capacity at $Stage; no upgrade or retry" }
}
function Assert-Blob([string]$Root,[string]$Path,[string]$Expected) {
    if ((git -C $Root rev-parse "HEAD:$Path").Trim() -ne $Expected -or (git -C $Root hash-object --no-filters -- $Path).Trim() -ne $Expected) { throw "Pinned source mismatch: $Path" }
}
function Fetch-Exact([string]$Root,[string]$Url,[string]$Commit) {
    if (Test-Path -LiteralPath $Root) { throw 'Expected fresh source path' }
    New-Item -ItemType Directory -Path $Root | Out-Null
    git -C $Root init -q
    git -C $Root config core.autocrlf false
    git -C $Root remote add origin $Url
    git -C $Root fetch --depth 1 --no-tags origin $Commit
    git -C $Root checkout --detach FETCH_HEAD
    if ((git -C $Root rev-parse HEAD).Trim() -ne $Commit) { throw 'Commit mismatch' }
    if (@(git -C $Root status --porcelain).Count -ne 0) { throw 'Unexpected source changes' }
}
Assert-Capacity 10 'initial'
$src=Join-Path $env:RUNNER_TEMP 'sakura-llama-source'
$patchRoot=Join-Path $env:RUNNER_TEMP 'sakura-port-source'
$build=Join-Path $env:RUNNER_TEMP 'sakura-vulkan-build'
$out=Join-Path $env:RUNNER_TEMP 'sakura-vulkan-evidence'
if ((Test-Path -LiteralPath $build) -or (Test-Path -LiteralPath $out)) { throw 'Expected fresh build/evidence paths' }
# Prefer the exact preinstalled SDK. Do not fetch/install it unless its license was expressly approved.
$sdk=Join-Path ($env:SystemDrive+'\') "VulkanSDK/$sdkVersion"
if (-not (Test-Path -LiteralPath (Join-Path $sdk 'Bin/glslc.exe'))) {
    if (-not $ApprovedSdkLicense) { throw 'Exact Vulkan SDK absent; explicit SDK license approval required before installation on hosted runner' }
    $installer=Join-Path $env:RUNNER_TEMP "vulkansdk-windows-X64-$sdkVersion.exe"
    if (Test-Path -LiteralPath $installer) { throw 'Expected fresh SDK download path' }
    curl.exe --fail --show-error --silent --proto '=https' --proto-redir '=https' --max-redirs 0 --max-time 300 --max-filesize 300000000 --output $installer "https://sdk.lunarg.com/sdk/download/$sdkVersion/windows/vulkan_sdk.exe"
    if ((Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash.ToLowerInvariant() -ne $sdkSha) { throw 'SDK installer hash mismatch' }
    $sig=Get-AuthenticodeSignature -LiteralPath $installer
    if ($sig.Status -ne 'Valid' -or -not $sig.SignerCertificate -or $sig.SignerCertificate.Subject -notmatch '\bLunarG\b') { throw 'SDK publisher signature not verified' }
    $psi=[Diagnostics.ProcessStartInfo]::new()
    $psi.FileName=$installer
    $psi.Arguments='--root "'+$sdk+'" --accept-licenses --default-answer --confirm-command install'
    $psi.UseShellExecute=$false
    $psi.CreateNoWindow=$true
    $proc=[Diagnostics.Process]::Start($psi)
    try { if (-not $proc.WaitForExit(600000)) { throw 'SDK install timed out; discard hosted runner' }; if ($proc.ExitCode -ne 0) { throw "SDK install failed: $($proc.ExitCode)" } } finally { $proc.Dispose() }
}
$env:VULKAN_SDK=$sdk
$glslc=Join-Path $sdk 'Bin/glslc.exe'
foreach ($f in @($glslc,(Join-Path $sdk 'Include/vulkan/vulkan.h'),(Join-Path $sdk 'Lib/vulkan-1.lib'))) { if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw 'SDK component absent' } }
$spirv=@(Get-ChildItem -LiteralPath $sdk -Recurse -File -Filter 'SPIRV-HeadersConfig.cmake')
if ($spirv.Count -ne 1) { throw 'Exact SDK SPIRV-Headers CMake package absent/ambiguous' }
$env:Path=(Join-Path $sdk 'Bin')+';'+$env:Path
Assert-Capacity 6 'after SDK'
Fetch-Exact $src 'https://github.com/ggml-org/llama.cpp.git' $upstream
Fetch-Exact $patchRoot 'https://github.com/danslo/neutrino2-vulkan.git' $port
foreach ($p in $upstreamPins.Keys) { Assert-Blob $src $p $upstreamPins[$p] }
Assert-Blob $patchRoot 'flake.nix' '63bc54e76f0dc53958db64ec14dfcad258e788a3'
Assert-Blob $patchRoot 'LICENSE' 'c367e59ffec901d0c531963ca04121a0586137b5'
$changedExpected=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($p in $patches.Keys) {
    Assert-Blob $patchRoot $p $patches[$p]
    $patch=Join-Path $patchRoot $p
    foreach ($line in Get-Content -LiteralPath $patch) {
        if ($line -match '^diff --git a/([^ ]+) b/([^ ]+)$') {
            if ($Matches[1] -ne $Matches[2] -or $Matches[2] -notmatch '^(ggml|src|tests)/[-A-Za-z0-9_./]+$' -or $Matches[2] -match '(^|/)\.\.(/|$)') { throw 'Unexpected patch path' }
            [void]$changedExpected.Add($Matches[2])
        }
    }
    git -C $src apply --index --check -- $patch
    git -C $src apply --index -- $patch
}
$changed=@(git -C $src diff --cached --name-only)
if (@(Compare-Object @($changedExpected|Sort-Object) @($changed|Sort-Object)).Count -ne 0) { throw 'Unexpected patched tree changes' }
$patchedTree=(git -C $src write-tree).Trim()
if ($patchedTree -notmatch '^[0-9a-f]{40}$') { throw 'Patched tree missing' }
Assert-Capacity 5 'before configure'
$vswhere=Join-Path ([Environment]::GetEnvironmentVariable('ProgramFiles(x86)')) 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs=(& $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Select-Object -First 1)
if (-not $vs) { throw 'MSVC x64 tools absent' }
$vcvars=Join-Path $vs 'VC/Auxiliary/Build/vcvars64.bat'
$vcStart=[Diagnostics.ProcessStartInfo]::new()
$vcStart.FileName=Join-Path $env:SystemRoot 'System32/cmd.exe'
$vcStart.Arguments='/d /s /c ""%SAKURA_VCVARS64%" && set"'
$vcStart.Environment['SAKURA_VCVARS64']=$vcvars
$vcStart.UseShellExecute=$false
$vcStart.RedirectStandardOutput=$true
$vcProcess=[Diagnostics.Process]::Start($vcStart)
try {
    $vcOutput=$vcProcess.StandardOutput.ReadToEnd()
    $vcProcess.WaitForExit()
    if ($vcProcess.ExitCode -ne 0) { throw "vcvars64 failed (exit $($vcProcess.ExitCode))" }
} finally { $vcProcess.Dispose() }
$vcOutput -split '\r?\n' | ForEach-Object {
    if ($_ -match '^([^=]+)=(.*)$' -and $Matches[1] -ne 'SAKURA_VCVARS64') { [Environment]::SetEnvironmentVariable($Matches[1],$Matches[2],'Process') }
}
foreach ($cmd in @('cl.exe','link.exe','dumpbin.exe','cmake','ninja')) { Get-Command $cmd -ErrorAction Stop | Out-Null }
if (-not $env:WindowsSdkDir -or -not (Test-Path -LiteralPath $env:WindowsSdkDir)) { throw 'Windows SDK absent' }
New-Item -ItemType Directory -Path $out | Out-Null
@("upstream=$upstream","port=$port","patched_tree=$patchedTree","recipe=$env:GITHUB_SHA","run=$env:GITHUB_RUN_ID","image=$env:ImageOS $env:ImageVersion","MSVC=$env:VCToolsVersion","WindowsSDK=$env:WindowsSDKVersion","VulkanSDK=$sdkVersion","VulkanSDKInstallerSHA256=$sdkSha","glslcSHA256=$((Get-FileHash -LiteralPath $glslc).Hash)") | Set-Content -LiteralPath (Join-Path $out 'provenance.txt') -Encoding utf8
cmake --version | Add-Content -LiteralPath (Join-Path $out 'provenance.txt')
ninja --version | Add-Content -LiteralPath (Join-Path $out 'provenance.txt')
& $glslc --version | Add-Content -LiteralPath (Join-Path $out 'provenance.txt')
$env:CMAKE_BUILD_PARALLEL_LEVEL='2'
$flags=@('-G','Ninja','-DCMAKE_BUILD_TYPE=Release','-DBUILD_SHARED_LIBS=OFF','-DGGML_BACKEND_DL=OFF','-DGGML_NATIVE=OFF','-DGGML_AVX=ON','-DGGML_AVX2=ON','-DGGML_FMA=ON','-DGGML_F16C=ON','-DGGML_AVX512=OFF','-DGGML_OPENMP=OFF','-DGGML_BLAS=OFF','-DGGML_VULKAN=ON','-DGGML_RPC=OFF','-DGGML_CCACHE=OFF','-DLLAMA_BUILD_COMMON=ON','-DLLAMA_BUILD_TOOLS=ON','-DLLAMA_BUILD_SERVER=ON','-DLLAMA_BUILD_TESTS=ON','-DLLAMA_BUILD_EXAMPLES=OFF','-DLLAMA_BUILD_APP=OFF','-DLLAMA_BUILD_UI=OFF','-DLLAMA_USE_PREBUILT_UI=OFF','-DLLAMA_CONNECT=OFF','-DLLAMA_OPENSSL=OFF','-DLLAMA_SUBPROCESS=OFF','-DLLAMA_LLGUIDANCE=OFF','-DFETCHCONTENT_FULLY_DISCONNECTED=ON',"-DSPIRV-Headers_DIR=$($spirv[0].Directory.FullName)")
$flags | Set-Content -LiteralPath (Join-Path $out 'build-flags.txt') -Encoding utf8
cmake -S $src -B $build @flags
cmake --build $build --config Release --parallel 2 --target llama-server test-backend-ops
$server=Join-Path $build 'bin/llama-server.exe'
$tests=Join-Path $build 'bin/test-backend-ops.exe'
foreach ($f in @($server,$tests)) { if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw 'Expected build output absent' }; if ((Get-Item -LiteralPath $f).Length -gt 300MB) { throw 'Unexpected binary size' } }
# Freshly compiled CPU-only synthetic operator test; no model, server, GPU, external request or user data.
& $tests test -b CPU -o MUL_MAT_ID_TB -p 'n_mats=2([,)]|$)' 2>&1 | Tee-Object -FilePath (Join-Path $out 'cpu-op-test.txt')
if ($LASTEXITCODE -ne 0) { throw 'Synthetic packed operator test failed' }
if (-not (Select-String -LiteralPath (Join-Path $out 'cpu-op-test.txt') -Pattern 'MUL_MAT_ID_TB.*OK' -Quiet)) { throw 'No positive packed CPU operator smoke result' }
$deps=@(dumpbin /DEPENDENTS $server)
$deps | Set-Content -LiteralPath (Join-Path $out 'server-dependencies.txt') -Encoding utf8
dumpbin /HEADERS $server | Set-Content -LiteralPath (Join-Path $out 'server-pe-headers.txt') -Encoding utf8
dumpbin /IMPORTS $server | Set-Content -LiteralPath (Join-Path $out 'server-imports.txt') -Encoding utf8
$names=@($deps|ForEach-Object { if ($_ -match '^\s+([A-Za-z0-9._-]+\.dll)\s*$') { $Matches[1].ToLowerInvariant() } }|Sort-Object -Unique)
if ($names -notcontains 'vulkan-1.dll') { throw 'Expected Vulkan loader dependency absent' }
foreach ($name in $names) {
    if ($name -match '^(api-ms-win-|ext-ms-win-)') { continue }
    if (-not (Test-Path -LiteralPath (Join-Path $env:SystemRoot "System32/$name") -PathType Leaf)) { throw "Unresolved runtime dependency: $name" }
}
$names | Set-Content -LiteralPath (Join-Path $out 'runtime-dll-names.txt') -Encoding utf8
Copy-Item -LiteralPath $server -Destination (Join-Path $out 'llama-server.exe')
Copy-Item -LiteralPath (Join-Path $src 'LICENSE') -Destination (Join-Path $out 'LICENSE-llama.cpp.txt')
Copy-Item -LiteralPath (Join-Path $patchRoot 'LICENSE') -Destination (Join-Path $out 'LICENSE-neutrino2-vulkan.txt')
# Preserve upstream vendored license files, but no SDK, runtime DLLs, model, source tree, build logs with user data or test executable.
$licenseRoot=Join-Path $out 'upstream-licenses'
New-Item -ItemType Directory -Path $licenseRoot | Out-Null
foreach ($p in @(git -C $src ls-files 'licenses/*' 'vendor/*/LICENSE*' 'vendor/*/COPYING*' 'vendor/*/NOTICE*')) {
    if ($p -notmatch '^(licenses|vendor)/[-A-Za-z0-9_./]+$' -or $p -match '(^|/)\.\.(/|$)') { throw 'Unexpected license path' }
    $f=Join-Path $src $p
    if (Test-Path -LiteralPath $f -PathType Leaf) {
        $dst=Join-Path $licenseRoot $p
        New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName($dst)) -Force | Out-Null
        Copy-Item -LiteralPath $f -Destination $dst
    }
}
@('Unsigned source-built candidate; not an admitted DONNY engine.','Hosted standard CPU runner, no actual Vulkan device, Arc 140V, model, game, vision, voice, or latency result.','No vendor Ocak binary, no weights or model conversion; first native trial requires independent publisher/closure/owner admission and actual packed GPU op readback.','Vulkan loader and Windows/VC runtime dependencies must be verified on target; not bundled.','Source patch order matches pinned upstream flake; draft patch compiled but draft never used in this recipe/trial.') | Set-Content -LiteralPath (Join-Path $out 'LIMITS.txt') -Encoding utf8
$files=@(Get-ChildItem -LiteralPath $out -Recurse -File|Sort-Object FullName)
$files|ForEach-Object { "$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant())  $([IO.Path]::GetRelativePath($out,$_.FullName).Replace('\','/'))" }|Set-Content -LiteralPath (Join-Path $out 'SHA256SUMS.txt') -Encoding utf8
