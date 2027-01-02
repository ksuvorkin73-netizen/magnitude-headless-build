param()
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$true
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') { throw 'Hosted Windows Actions only; never run on target host' }
$upstream='1579b02545274244eb159d204218d8dfab37baf0'
$port='82695989d15dcdacbbb5affe2db4de67a5612c1f'
$vcpkgCommit='d07e37a8b507a250a09696253b41e1a82df0240e'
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
# Source-only open-source Vulkan toolchain on disposable hosted runner.
# Use the trusted runner's existing vcpkg executable, exact public registry tree, no SDK installer.
if (-not $env:VCPKG_INSTALLATION_ROOT) { throw 'Preinstalled vcpkg root unavailable' }
$vcpkgTool=Join-Path $env:VCPKG_INSTALLATION_ROOT 'vcpkg.exe'
if (-not (Test-Path -LiteralPath $vcpkgTool -PathType Leaf)) { throw 'Preinstalled vcpkg binary absent' }
$vcpkgRoot=Join-Path $env:RUNNER_TEMP 'sakura-vcpkg-registry'
Fetch-Exact $vcpkgRoot 'https://github.com/microsoft/vcpkg.git' $vcpkgCommit
$vcpkgPins=@{
    'ports/shaderc/vcpkg.json'='c91a3ec94f5a57ff7257301fe2ed6a39abfd9cee'
    'ports/shaderc/portfile.cmake'='2eca9b5eb2752aa84b4086927e34676202f3df19'
    'ports/glslang/vcpkg.json'='9a71cb423f21f73d579e25329ea5aa4dd314e6c0'
    'ports/glslang/portfile.cmake'='b0a8ce4010454b178bdd9524dd21faaa63338a5d'
    'ports/spirv-tools/vcpkg.json'='2cbb643e5bdc11442c51c7c73f42e766eaba6cbb'
    'ports/spirv-tools/portfile.cmake'='63ddb65c21215d58d780b3efe935f8dd57e0537b'
    'ports/spirv-headers/vcpkg.json'='138c0d0681eb9830446402f2d8cf5309c3c31482'
    'ports/spirv-headers/portfile.cmake'='8271fc7239529e7314045bdac5a3cab8f8db7924'
    'ports/vulkan-headers/vcpkg.json'='0a8e2df63129b5b303c610870ecf9289d87b3d0f'
    'ports/vulkan-headers/portfile.cmake'='595c95e1bd5f811af59b446a1061f59637945b63'
    'ports/vulkan-loader/vcpkg.json'='502276e04af4b320da4480297b946782c16f350d'
    'ports/vulkan-loader/portfile.cmake'='a6b99696119902efb8a06569f46134171b6a30c8'
    'ports/vcpkg-cmake/vcpkg.json'='6e1184261eb399261ce59441e7e269acab5c488e'
    'ports/vcpkg-cmake/portfile.cmake'='0b7dd502017ef7ccffa2638e29f203fee7b3d964'
    'ports/vcpkg-cmake-config/vcpkg.json'='d9c6b6dc1819f7a287f3d3cc03ab580ead8a2d01'
    'ports/vcpkg-cmake-config/portfile.cmake'='fc3dbafd51847b5a4d427455c73a7f77527cd676'
    'scripts/cmake/vcpkg_find_acquire_program(PYTHON3).cmake'='0bfbb2e7bc7a299da82dd0145a5330d430767a77'
    'scripts/cmake/vcpkg_find_acquire_program(PKGCONFIG).cmake'='3a5ee045e17bf9126a05b67dbd8d5be37cbf31af'
    'LICENSE.txt'='4d23e0e39b2531c41499e7b1c5ec0efffd15c6b6'
}
foreach ($p in $vcpkgPins.Keys) { Assert-Blob $vcpkgRoot $p $vcpkgPins[$p] }
$triplets=Join-Path $env:RUNNER_TEMP 'sakura-vcpkg-triplets'
if (Test-Path -LiteralPath $triplets) { throw 'Expected fresh triplet path' }
New-Item -ItemType Directory -Path $triplets | Out-Null
@('set(VCPKG_TARGET_ARCHITECTURE x64)','set(VCPKG_CRT_LINKAGE dynamic)','set(VCPKG_LIBRARY_LINKAGE static)','set(VCPKG_BUILD_TYPE release)') | Set-Content -LiteralPath (Join-Path $triplets 'x64-sakura-release.cmake') -Encoding ascii
# The loader port intentionally forces its own dynamic library; shaderc/glslang are static.
$vcpkgArgs=@('install','shaderc','vulkan-headers','vulkan-loader','spirv-headers','--classic','--triplet=x64-sakura-release','--host-triplet=x64-windows',"--vcpkg-root=$vcpkgRoot","--overlay-triplets=$triplets",'--binarysource=clear','--clean-buildtrees-after-build','--clean-packages-after-build')
$env:VCPKG_DISABLE_METRICS='1'
$env:VCPKG_MAX_CONCURRENCY='2'
$env:VCPKG_BINARY_SOURCES='clear'
$env:X_VCPKG_ASSET_SOURCES='clear'
Remove-Item Env:VCPKG_OVERLAY_PORTS,Env:VCPKG_OVERLAY_TRIPLETS,Env:VULKAN_SDK -ErrorAction SilentlyContinue
$expectedVersions=@{
    'shaderc:x64-sakura-release'='2026.2'
    'glslang:x64-sakura-release'='16.7.0'
    'spirv-tools:x64-sakura-release'='1.4.363.0'
    'spirv-headers:x64-sakura-release'='1.4.363.0'
    'vulkan-headers:x64-sakura-release'='1.4.363.0'
    'vulkan-loader:x64-sakura-release'='1.4.363.0#1'
    'vcpkg-cmake:x64-windows'='2026-11-09'
    'vcpkg-cmake-config:x64-windows'='2026-07-21'
}
$vcpkgVersion=(& $vcpkgTool version | Out-String).Trim()
$vcpkgPlan=@(& $vcpkgTool @vcpkgArgs --dry-run)
$planned=@($vcpkgPlan|ForEach-Object { if ($_ -match '^\s*(?:\*\s*)?([a-z0-9-]+)(?:\[core\])?:([a-z0-9-]+)@') { ($Matches[1]+':'+$Matches[2]) } }|Sort-Object -Unique)
if (@(Compare-Object @($expectedVersions.Keys|Sort-Object) $planned).Count -ne 0) { throw 'Unexpected vcpkg dependency plan; stop without compiling' }
& $vcpkgTool @vcpkgArgs
$vcpkgList=@(& $vcpkgTool list "--vcpkg-root=$vcpkgRoot")
$actual=@{}
foreach ($line in $vcpkgList) {
    if ($line -match '^([a-z0-9-]+:[a-z0-9-]+)\s+([^\s]+)') { $actual[$Matches[1]]=$Matches[2] }
}
if (@(Compare-Object @($expectedVersions.Keys|Sort-Object) @($actual.Keys|Sort-Object)).Count -ne 0) { throw 'Unexpected installed dependency closure' }
foreach ($key in $expectedVersions.Keys) { if ($actual[$key] -ne $expectedVersions[$key]) { throw "Dependency version mismatch: $key" } }
$depsRoot=Join-Path $vcpkgRoot 'installed/x64-sakura-release'
$glslc=Join-Path $depsRoot 'tools/shaderc/glslc.exe'
$vkInclude=Join-Path $depsRoot 'include'
$vkLib=Join-Path $depsRoot 'lib/vulkan-1.lib'
$vkLoader=Join-Path $depsRoot 'bin/vulkan-1.dll'
foreach ($f in @($glslc,(Join-Path $vkInclude 'vulkan/vulkan.h'),$vkLib,$vkLoader)) { if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw "Required open source toolchain file absent: $f" } }
$spirv=@(Get-ChildItem -LiteralPath (Join-Path $depsRoot 'share/spirv-headers') -File | Where-Object Name -In @('SPIRV-HeadersConfig.cmake','spirv-headers-config.cmake'))
if ($spirv.Count -ne 1) { throw 'Exact SPIRV-Headers CMake package absent/ambiguous' }
# Runner-only loader path: never redistribute the DLL or alter Claw's driver/loader.
$env:Path=(Join-Path $depsRoot 'bin')+';'+(Join-Path $depsRoot 'tools/shaderc')+';'+$env:Path
Assert-Capacity 6 'after open-source Vulkan dependencies'
Fetch-Exact $src 'https://github.com/ggml-org/llama.cpp.git' $upstream
if ((git -C $src rev-parse 'HEAD^{tree}').Trim() -cne 'a78720d389bb2f04a43727bae444326a7587b343') { throw 'Pinned upstream tree mismatch' }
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
            # Save the two path captures before any further regex mutates $Matches.
            $from=$Matches[1]
            $to=$Matches[2]
            if ($from -cne $to -or $to -cnotmatch '^(ggml|src|tests)/[-A-Za-z0-9_./]+$' -or $to -match '(^|/)\.\.(/|$)') { throw 'Unexpected patch path' }
            [void]$changedExpected.Add($to)
        }
    }
    git -C $src apply --index --check -- $patch
    git -C $src apply --index -- $patch
}
function Assert-PatchedTree([string]$Root,[Collections.Generic.HashSet[string]]$Expected,[ValidateSet('port','header-fix','sentinel-fix')][string]$Phase) {
    $expectedTree=switch ($Phase) {
        'port' { 'f53d2e339b1353c025cde2e5381c1a32bff464d7' }
        'header-fix' { 'a041c7c74a0b4232e0f898ed26c1c1a9dadd8865' }
        'sentinel-fix' { '571bed4d1dad589f338e05f8182af652682ec43f' }
    }
    [string[]]$changed=@(git -C $Root diff --cached --name-only --no-renames)
    if ($Expected.Count -ne 43 -or $changed.Count -ne 43 -or -not $Expected.SetEquals($changed)) { throw 'Unexpected patched net path set' }
    [Array]::Sort($changed,[StringComparer]::Ordinal)
    $listBytes=[Text.Encoding]::UTF8.GetBytes(($changed -join "`n")+"`n")
    $listHash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($listBytes)).ToLowerInvariant()
    if ($listHash -cne 'c0c67020994d2ba3601ae1fbc4a82e4d0295feb3a6964b8cf70f2b98949cab7c') { throw 'Pinned patched path list mismatch' }
    $tree=(git -C $Root write-tree).Trim()
    if ($tree -cne $expectedTree) { throw 'Pinned patched tree mismatch' }
    if (@(git -C $Root diff --name-only --no-renames).Count -ne 0 -or @(git -C $Root ls-files --others).Count -ne 0) { throw 'Patched source worktree changed outside staged tree' }
    return $tree
}
$portTree=Assert-PatchedTree $src $changedExpected 'port'
# Local portability fix to test TU only: MSVC needs the standard declarations explicitly.
$testSource=Join-Path $src 'tests/test-backend-ops.cpp'
if ((git -C $src rev-parse ':tests/test-backend-ops.cpp').Trim() -cne 'df013b63794afc5f3a57a706bdaaa3ba938cdade' -or (Get-FileHash -LiteralPath $testSource -Algorithm SHA256).Hash.ToLowerInvariant() -cne '0fa046b74d4c2044bb0cb8fc63b01fe7ccedb260a5c3a99ecee42c1b7f26485b') { throw 'Patched test source mismatch before header fix' }
$testPatch=Join-Path $env:RUNNER_TEMP 'sakura-msvc-test-headers.diff'
if (Test-Path -LiteralPath $testPatch) { throw 'Expected fresh test-patch path' }
$patchText=@'
--- a/tests/test-backend-ops.cpp
+++ b/tests/test-backend-ops.cpp
@@ -33,8 +33,10 @@
 #include <ctime>
 #include <future>
 #include <fstream>
+#include <map>
 #include <memory>
 #include <mutex>
+#include <numeric>
 #include <random>
 #include <regex>
 #include <set>
'@
[IO.File]::WriteAllText($testPatch,$patchText.Replace("`r`n","`n")+"`n",[Text.UTF8Encoding]::new($false))
if ((Get-FileHash -LiteralPath $testPatch -Algorithm SHA256).Hash.ToLowerInvariant() -cne 'd82874d497091a07ed400e7ff1401f0e3e7258f64b3ec897b08ffa139bdc1b5c') { throw 'Header fix patch mismatch' }
git -C $src apply --index --check -- $testPatch
git -C $src apply --index -- $testPatch
if ((git -C $src rev-parse ':tests/test-backend-ops.cpp').Trim() -cne 'cf212a317cfe42a439b322aa1dad18f035a81dc5' -or (Get-FileHash -LiteralPath $testSource -Algorithm SHA256).Hash.ToLowerInvariant() -cne '7b675bed587ded937b983b835c9812f486b404f2fb67d0a66c427c047b73bc62') { throw 'Patched test source mismatch after header fix' }
$headerTree=Assert-PatchedTree $src $changedExpected 'header-fix'
# Test fixture only: custom initializer omitted the harness's named F32 canaries.
if ((git -C $src rev-parse ':tests/test-backend-ops.cpp').Trim() -cne 'cf212a317cfe42a439b322aa1dad18f035a81dc5' -or (Get-FileHash -LiteralPath $testSource -Algorithm SHA256).Hash.ToLowerInvariant() -cne '7b675bed587ded937b983b835c9812f486b404f2fb67d0a66c427c047b73bc62') { throw 'Patched test source mismatch before sentinel fix' }
$sentinelPatch=Join-Path $env:RUNNER_TEMP 'sakura-test-sentinel-init.diff'
if (Test-Path -LiteralPath $sentinelPatch) { throw 'Expected fresh sentinel-patch path' }
$sentinelPatchText=@'
--- a/tests/test-backend-ops.cpp
+++ b/tests/test-backend-ops.cpp
@@ -7121,6 +7121,12 @@
     }
 
     void initialize_tensors(ggml_context * ctx) override {
+        // The harness checks these F32 canaries as graph nodes, so initialize only its sentinels.
+        for (ggml_tensor * t = ggml_get_first_tensor(ctx); t != nullptr; t = ggml_get_next_tensor(ctx, t)) {
+            if (std::find(sentinels.begin(), sentinels.end(), t) != sentinels.end()) {
+                init_tensor_uniform(t);
+            }
+        }
         std::mt19937 rng(1234);
         for (const char * name : {"data", "codebook"}) {
             ggml_tensor * t = ggml_get_tensor(ctx, name);
'@
[IO.File]::WriteAllText($sentinelPatch,$sentinelPatchText.Replace("`r`n","`n")+"`n",[Text.UTF8Encoding]::new($false))
if ((Get-FileHash -LiteralPath $sentinelPatch -Algorithm SHA256).Hash.ToLowerInvariant() -cne 'f464513e850c7c57a1aaa208a735599bc14c98a66909493821b5b2a08ac7ad21') { throw 'Sentinel fixture patch mismatch' }
git -C $src apply --index --check -- $sentinelPatch
git -C $src apply --index -- $sentinelPatch
if ((git -C $src rev-parse ':tests/test-backend-ops.cpp').Trim() -cne 'c07cda6590ea953ee61f3ffad856d66d43aef91b' -or (Get-FileHash -LiteralPath $testSource -Algorithm SHA256).Hash.ToLowerInvariant() -cne '0e414d0322d3c653bd8bba4b9a4b4bd55c7c8b3ec943fd7841cbeb83fa1dda7b') { throw 'Patched test source mismatch after sentinel fix' }
$patchedTree=Assert-PatchedTree $src $changedExpected 'sentinel-fix'
$guardPatch=Join-Path $PSScriptRoot 'joined83-vulkan-forward.diff'
$guardPin='c1927a556c6980ba2f88f166401cbc6b272299b07df89b95d6e62ff4efe775bf'
if ((Get-FileHash -LiteralPath $guardPatch -Algorithm SHA256).Hash.ToLowerInvariant() -cne $guardPin) { throw 'Unexpected guard delta' }
$guardPins=[ordered]@{
    'ggml/src/ggml-backend.cpp'=@('88def150521abb73e60d585a6485b8925d01409d','bd064a79cc1ae25e89f7e9081f48bedf020af2c9')
    'ggml/src/ggml-vulkan/ggml-vulkan-types.h'=@('eb2c5889175671c37aeaa577a1b745bca716f0ce','8a2bf212a2f46b090af47494f1c4003b4e6f8e95')
    'ggml/src/ggml-vulkan/ggml-vulkan.cpp'=@('a8623f28347ef8934e44c93483c3b4588c63028c','19aa00bcfdf12042de2e2292cd5269cb95231a68')
    'tools/server/server.cpp'=@('de5bea8b47bb42af0f3a8887c84b7c7e7d332ed7','6ceee4444f673a6bd90e60fb913df69120420410')
    'tools/server/server-context.cpp'=@('d6be6561b03df6099866945530db15653005f941','b2d24201e5b43d9858eb09e72174c939a59c863a')
}
function Assert-GuardTree {
    $tree=(git -C $src write-tree).Trim()
    $actual=@(git -C $src diff --name-only --no-renames $patchedTree $tree --)
    if ($actual.Count -ne $guardPins.Count -or @(git -C $src diff --name-only --no-renames).Count -ne 0 -or @(git -C $src ls-files --others).Count -ne 0) { throw 'Guard change set' }
    foreach ($path in $guardPins.Keys) {
        if ($actual -cnotcontains $path -or (git -C $src rev-parse "$($patchedTree):$path").Trim() -cne $guardPins[$path][0] -or
            (git -C $src rev-parse "$($tree):$path").Trim() -cne $guardPins[$path][1] -or
            (git -C $src hash-object --no-filters -- $path).Trim() -cne $guardPins[$path][1] -or
            !(git -C $src ls-tree $tree -- $path).StartsWith('100644 blob ')) { throw "Guard bytes: $path" }
    }
    return $tree
}
git -C $src apply --index --check --whitespace=error -- $guardPatch
git -C $src apply --index --whitespace=error -- $guardPatch
$guardTree=Assert-GuardTree

$initialGuardTree=$guardTree
$readbackPins=[ordered]@{}
$noBom=[Text.UTF8Encoding]::new($false,$true)
function Replace-UniqueGuardLine([string]$old,[string]$new) {
    $old=$old.Replace("`r`n","`n")
    $new=$new.Replace("`r`n","`n")
    $p=$script:guardText.IndexOf($old,[StringComparison]::Ordinal)
    if ($p -lt 0 -or $p -ne $script:guardText.LastIndexOf($old,[StringComparison]::Ordinal)) {throw 'Missing or ambiguous guard text'}
    $script:guardText=$script:guardText.Replace($old,$new)
}
$path='ggml/src/ggml-backend.cpp'
$target=Join-Path $src $path
$guardText=$noBom.GetString([IO.File]::ReadAllBytes($target))
if ((git -C $src hash-object --no-filters -- $path).Trim() -cne $guardPins[$path][1]) {throw 'Guard preimage'}
$pre=@'
static std::atomic<uint64_t> completed_tb{0}, completed_nf{0};
'@
$post=@'
static std::atomic<uint64_t> completed_tb{0}, completed_nf{0}, non_gpu{0};
uint64_t cpu_nodes() { return non_gpu.load(); }
'@
Replace-UniqueGuardLine $pre $post
$pre=@'
                    donny_packed::reject();
                    return GGML_STATUS_FAILED;
'@
$post=@'
                    ++donny_packed::non_gpu;
                    donny_packed::reject();
                    return GGML_STATUS_FAILED;
'@
Replace-UniqueGuardLine $pre $post
$expected=[Security.Cryptography.SHA256]::HashData($noBom.GetBytes($guardText))
$readbackPins[$path]=[Convert]::ToHexString($expected)
[IO.File]::WriteAllText($target,$guardText,$noBom)
git -C $src add -- $path
if ($LASTEXITCODE -ne 0) {throw 'Could not stage declared source'}
$guardPins[$path][1]=(git -C $src hash-object --no-filters -- $path).Trim()
$path='ggml/src/ggml-vulkan/ggml-vulkan.cpp'
$target=Join-Path $src $path
$guardText=$noBom.GetString([IO.File]::ReadAllBytes($target))
if ((git -C $src hash-object --no-filters -- $path).Trim() -cne $guardPins[$path][1]) {throw 'Guard preimage'}
$pre=@'
static std::atomic<bool> bound{false};
'@
$post=@'
static std::atomic<bool> bound{false};
}
// One private child-to-owner measurement stream. It has no command, path,
// network endpoint, signing material or authority over process admission.
#include <string>
#include <cstring>
#include <bcrypt.h>
#pragma comment(lib, "bcrypt.lib")
namespace donny_packed {
void reject();
uint64_t current();
bool advanced(uint64_t, uint64_t);
uint64_t cpu_nodes();
static struct Evidence {
    SRWLOCK lock = SRWLOCK_INIT;
    HANDLE output = nullptr;
    uint64_t attempt[2] = {};
    unsigned char transport[32] = {};
    uint64_t birth = 0, luid = 0, phase = 1, submitted = 0;
    uint64_t tb = 0, nf = 0, completed = 0;
} evidence;
struct Exclusive {
    Exclusive() { AcquireSRWLockExclusive(&evidence.lock); }
    ~Exclusive() { ReleaseSRWLockExclusive(&evidence.lock); }
};
bool open_evidence(std::string & channel) {
    const Exclusive lock;
    auto & e = evidence;
    wchar_t raw[50] = {};
    constexpr auto name = L"DONNY_DISPATCH_V1";
    if (!channel.empty() || e.output || GetEnvironmentVariableW(name, raw, 50) != 48 ||
        !SetEnvironmentVariableW(name, nullptr)) return false;
    uint64_t parts[3] = {};
    for (unsigned i = 0; i < 48; ++i) {
        const auto c = raw[i];
        if (!(c >= L'0' && c <= L'9') && !(c >= L'a' && c <= L'f')) return false;
        parts[i/16] = (parts[i/16]<<4) | uint64_t(c <= L'9' ? c-L'0' : c-L'a'+10);
    }
    HANDLE h = reinterpret_cast<HANDLE>(uintptr_t(parts[0]));
    DWORD flags = 0;
    FILETIME birth{}, end{}, kernel{}, user{};
    if (!h || !(parts[1]|parts[2]) || GetFileType(h) != FILE_TYPE_PIPE ||
        !GetHandleInformation(h, &flags) || !(flags & HANDLE_FLAG_INHERIT) ||
        !SetHandleInformation(h, HANDLE_FLAG_INHERIT, 0) ||
        !GetProcessTimes(GetCurrentProcess(), &birth, &end, &kernel, &user)) return false;
    e.birth = (uint64_t(birth.dwHighDateTime)<<32) | birth.dwLowDateTime;
    e.attempt[0] = parts[1]; e.attempt[1] = parts[2];
    // Server-only ephemeral HTTP authentication. Never put it in argv, the
    // environment, the public endpoint, the signed profile or a log.
    if (BCryptGenRandom(nullptr,e.transport,32,BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0) return false;
    unsigned any = 0;
    channel.reserve(64);
    for (unsigned char b : e.transport) {
        any |= b;
        channel += "0123456789abcdef"[b>>4];
        channel += "0123456789abcdef"[b&15];
    }
    if (!any) return false;
    e.output = h;
    return e.birth != 0;
}
static void selected_device(uint64_t luid) {
    const Exclusive lock;
    auto & e = evidence;
    if (!e.output || !luid || e.luid) { reject(); return; }
    e.luid = luid;
}
static void submitted_at(uint64_t tag, uint64_t tick) {
    const Exclusive lock;
    auto & e = evidence;
    if (!tick || tag != e.phase || !e.luid || !e.output) { reject(); return; }
    if (!e.submitted) e.submitted = tick;
}
static void fenced_on_queue(unsigned mask, uint64_t tag) {
    const Exclusive lock;
    auto & e = evidence;
    if (tag != e.phase || !e.submitted || !mask || (mask & ~3u)) { reject(); return; }
    if (mask & 1u) e.tb = e.luid;
    if (mask & 2u) e.nf = e.luid;
    e.completed = GetTickCount64();
}
// Call only after advanced() verified this generation, including CPU veto.
// One warmup then two preflight responses and six complete measurements.
// Partial SSE chunks and the public health endpoint cannot publish a record.
bool publish_evidence(bool warmup) {
    const Exclusive lock;
    auto & e = evidence;
    if (!e.output || warmup != (e.phase == 1) || current() != e.phase ||
        e.phase > 9 || !e.luid || e.tb != e.luid || e.nf != e.luid ||
        !e.submitted || e.completed < e.submitted || !advanced(0,0)) return false;
    uint64_t wire[16] = {
        0x3130474e59444b56ull, e.attempt[0], e.attempt[1], GetCurrentProcessId(), e.birth,
        e.phase, e.tb, e.nf, e.submitted, e.completed, GetTickCount64(), cpu_nodes()
    };
    static_assert(sizeof wire == 128, "dispatch wire");
    if (warmup) std::memcpy(wire+12, e.transport, sizeof e.transport);
    SecureZeroMemory(e.transport, sizeof e.transport);
    DWORD sent = 0;
    const DWORD bytes = warmup ? 128u : 96u;
    const bool ok = WriteFile(e.output,wire,bytes,&sent,nullptr) && sent == bytes;
    SecureZeroMemory(wire, sizeof wire);
    if (!ok) return false;
    ++e.phase;
    e.tb = e.nf = e.submitted = e.completed = 0;
    return true;
}
}
namespace donny_packed {
'@
Replace-UniqueGuardLine $pre $post
$pre=@'
    if (ok) ctx->donny_bound = VkPhysicalDevice(ctx->device->physical_device);
'@
$post=@'
    if (ok) {
        selected_device(value);
        ctx->donny_bound = VkPhysicalDevice(ctx->device->physical_device);
    }
'@
Replace-UniqueGuardLine $pre $post
$pre=@'
    ctx->p->q->handle->submit(submit_infos, fence);
    if (ctx->donny_ops) {
'@
$post=@'
    const uint64_t donny_submit = ctx->donny_ops ? GetTickCount64() : 0;
    ctx->p->q->handle->submit(submit_infos, fence);
    if (ctx->donny_ops) {
'@
Replace-UniqueGuardLine $pre $post
$pre=@'
            owner->donny_submitted_at = ctx->donny_recorded_at;
'@
$post=@'
            donny_packed::submitted_at(ctx->donny_recorded_at, donny_submit);
            owner->donny_submitted_at = ctx->donny_recorded_at;
'@
Replace-UniqueGuardLine $pre $post
$pre=@'
                donny_packed::complete(ctx->donny_submitted, ctx->donny_submitted_at);
'@
$post=@'
                donny_packed::complete(ctx->donny_submitted, ctx->donny_submitted_at);
                donny_packed::fenced_on_queue(ctx->donny_submitted, ctx->donny_submitted_at);
'@
Replace-UniqueGuardLine $pre $post
$expected=[Security.Cryptography.SHA256]::HashData($noBom.GetBytes($guardText))
$readbackPins[$path]=[Convert]::ToHexString($expected)
[IO.File]::WriteAllText($target,$guardText,$noBom)
git -C $src add -- $path
if ($LASTEXITCODE -ne 0) {throw 'Could not stage declared source'}
$guardPins[$path][1]=(git -C $src hash-object --no-filters -- $path).Trim()
$path='tools/server/server.cpp'
$target=Join-Path $src $path
$guardText=$noBom.GetString([IO.File]::ReadAllBytes($target))
if ((git -C $src hash-object --no-filters -- $path).Trim() -cne $guardPins[$path][1]) {throw 'Guard preimage'}
$pre=@'
bool begin();
bool advanced(uint64_t, uint64_t);
'@
$post=@'
bool begin();
bool advanced(uint64_t, uint64_t);
bool open_evidence(std::string &);
bool publish_evidence(bool);
'@
Replace-UniqueGuardLine $pre $post
$pre=@'
    const bool managed = role.is_managed_by_router();
    const std::string model_name = server_get_model_name(params);
'@
$post=@'
    const bool managed = role.is_managed_by_router();
    if (managed || !params.api_keys.empty() || params.hostnames.size() != 1 ||
        *params.hostnames.begin() != "127.0.0.1") return 1;
    {
        std::string channel;
        if (!donny_packed::open_evidence(channel) || channel.size() != 64) return 1;
        params.api_keys.insert(params.api_keys.end(), std::move(channel));
    }
    const std::string model_name = server_get_model_name(params);
'@
Replace-UniqueGuardLine $pre $post
$pre=@'
    if (params.n_parallel != 1 || !params.warmup || !donny_packed::begin() ||
        !ctx_server.load_model(params) || !donny_packed::advanced(0, 0)) {
'@
$post=@'
    if (params.n_parallel != 1 || !params.warmup || !donny_packed::begin() ||
        !ctx_server.load_model(params) || !donny_packed::advanced(0, 0) || !donny_packed::publish_evidence(true)) {
'@
Replace-UniqueGuardLine $pre $post
$expected=[Security.Cryptography.SHA256]::HashData($noBom.GetBytes($guardText))
$readbackPins[$path]=[Convert]::ToHexString($expected)
[IO.File]::WriteAllText($target,$guardText,$noBom)
git -C $src add -- $path
if ($LASTEXITCODE -ne 0) {throw 'Could not stage declared source'}
$guardPins[$path][1]=(git -C $src hash-object --no-filters -- $path).Trim()
$path='tools/server/server-context.cpp'
$target=Join-Path $src $path
$guardText=$noBom.GetString([IO.File]::ReadAllBytes($target))
if ((git -C $src hash-object --no-filters -- $path).Trim() -cne $guardPins[$path][1]) {throw 'Guard preimage'}
$pre=@'
void snapshot(uint64_t &, uint64_t &);
bool advanced(uint64_t, uint64_t);
'@
$post=@'
void snapshot(uint64_t &, uint64_t &);
bool advanced(uint64_t, uint64_t);
bool publish_evidence(bool);
void reject();
'@
Replace-UniqueGuardLine $pre $post
$pre=@'
        if (!packed_output(slot)) return;
        auto res = std::make_unique<server_task_result_cmpl_final>();
'@
$post=@'
        if (!packed_output(slot)) return;
        if (!donny_packed::publish_evidence(false)) {
            donny_packed::reject();
            slot.donny_failed = true;
            send_error(slot, "Missing device receipt", ERROR_TYPE_SERVER);
            return;
        }
        auto res = std::make_unique<server_task_result_cmpl_final>();
'@
Replace-UniqueGuardLine $pre $post
$expected=[Security.Cryptography.SHA256]::HashData($noBom.GetBytes($guardText))
$readbackPins[$path]=[Convert]::ToHexString($expected)
[IO.File]::WriteAllText($target,$guardText,$noBom)
git -C $src add -- $path
if ($LASTEXITCODE -ne 0) {throw 'Could not stage declared source'}
$guardPins[$path][1]=(git -C $src hash-object --no-filters -- $path).Trim()
function Assert-ReceiptTree {
    foreach ($path in $readbackPins.Keys) {
        if ((Get-FileHash -LiteralPath (Join-Path $src $path) -Algorithm SHA256).Hash -cne $readbackPins[$path]) {throw 'Receipt tree changed'}
    }
    return Assert-GuardTree
}
$guardTree=Assert-ReceiptTree
if ($initialGuardTree -ceq $guardTree -or $readbackPins.Count -ne 4) {throw 'Receipt stage absent'}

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
@("upstream=$upstream","port=$port","port_tree=$portTree","header_tree=$headerTree","pre_guard_tree=$patchedTree","pre_receipt_tree=$initialGuardTree","dispatch_format=VKDYNG01","patched_tree=$guardTree","guard_sha256=$guardPin","test_header_patch_sha256=d82874d497091a07ed400e7ff1401f0e3e7258f64b3ec897b08ffa139bdc1b5c","test_sentinel_patch_sha256=f464513e850c7c57a1aaa208a735599bc14c98a66909493821b5b2a08ac7ad21","recipe=$env:GITHUB_SHA","run=$env:GITHUB_RUN_ID","image=$env:ImageOS $env:ImageVersion","MSVC=$env:VCToolsVersion","WindowsSDK=$env:WindowsSDKVersion","vcpkgRegistry=$vcpkgCommit","vcpkgExecutableSHA256=$((Get-FileHash -LiteralPath $vcpkgTool).Hash)","vcpkgTool=$vcpkgVersion","glslcSHA256=$((Get-FileHash -LiteralPath $glslc).Hash)","vulkanImportLibSHA256=$((Get-FileHash -LiteralPath $vkLib).Hash)","runnerVulkanLoaderSHA256=$((Get-FileHash -LiteralPath $vkLoader).Hash)") | Set-Content -LiteralPath (Join-Path $out 'provenance.txt') -Encoding utf8
$vcpkgPlan | Set-Content -LiteralPath (Join-Path $out 'vcpkg-plan.txt') -Encoding utf8
$vcpkgList | Set-Content -LiteralPath (Join-Path $out 'vcpkg-versions.txt') -Encoding utf8
cmake --version | Add-Content -LiteralPath (Join-Path $out 'provenance.txt')
ninja --version | Add-Content -LiteralPath (Join-Path $out 'provenance.txt')
& $glslc --version | Add-Content -LiteralPath (Join-Path $out 'provenance.txt')
$env:CMAKE_BUILD_PARALLEL_LEVEL='2'
$flags=@('-G','Ninja','-DCMAKE_BUILD_TYPE=Release','-DBUILD_SHARED_LIBS=OFF','-DGGML_BACKEND_DL=OFF','-DGGML_NATIVE=OFF','-DGGML_AVX=ON','-DGGML_AVX2=ON','-DGGML_FMA=ON','-DGGML_F16C=ON','-DGGML_AVX512=OFF','-DGGML_OPENMP=OFF','-DGGML_BLAS=OFF','-DGGML_VULKAN=ON','-DGGML_RPC=OFF','-DGGML_CCACHE=OFF','-DLLAMA_BUILD_COMMON=ON','-DLLAMA_BUILD_TOOLS=ON','-DLLAMA_BUILD_SERVER=ON','-DLLAMA_BUILD_TESTS=ON','-DLLAMA_BUILD_EXAMPLES=OFF','-DLLAMA_BUILD_APP=OFF','-DLLAMA_BUILD_UI=OFF','-DLLAMA_USE_PREBUILT_UI=OFF','-DLLAMA_CONNECT=OFF','-DLLAMA_OPENSSL=OFF','-DLLAMA_SUBPROCESS=OFF','-DLLAMA_LLGUIDANCE=OFF','-DFETCHCONTENT_FULLY_DISCONNECTED=ON',"-DSPIRV-Headers_DIR=$($spirv[0].Directory.FullName)","-DVulkan_INCLUDE_DIR=$vkInclude","-DVulkan_LIBRARY=$vkLib","-DVulkan_GLSLC_EXECUTABLE=$glslc")
$flags | Set-Content -LiteralPath (Join-Path $out 'build-flags.txt') -Encoding utf8
cmake -S $src -B $build @flags
cmake --build $build --config Release --parallel 2 --target llama-server test-backend-ops
$server=Join-Path $build 'bin/llama-server.exe'
$tests=Join-Path $build 'bin/test-backend-ops.exe'
foreach ($f in @($server,$tests)) { if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw 'Expected build output absent' }; if ((Get-Item -LiteralPath $f).Length -gt 300MB) { throw 'Unexpected binary size' } }
# Freshly compiled CPU-only synthetic operator test; no model, server, GPU, external request or user data.
& $tests test -b CPU -o MUL_MAT_ID_TB -p 'n_mats=2([,)]|$)' 2>&1 | Tee-Object -FilePath (Join-Path $out 'cpu-op-test.txt')
if ($LASTEXITCODE -ne 0) { throw 'Synthetic packed operator test failed' }
$smokeLines=@(Get-Content -LiteralPath (Join-Path $out 'cpu-op-test.txt'))
foreach ($rate in 4..8) {
    $label=[regex]::Escape("MUL_MAT_ID_TB(n_mats=2,n_used=2,b=1,m=64,n=1,k=576,rate=$rate,situ=0):")
    $marker='^\s*'+$label+'\s*(?:\x1b\[[0-9;]*m)*OK(?:\x1b\[[0-9;]*m)*\s*$'
    $rateMatches=@($smokeLines|Where-Object { $_ -cmatch $marker })
    if ($rateMatches.Count -ne 1) { throw "Missing or duplicate positive packed CPU smoke result for rate $rate" }
}
if (@($smokeLines|Where-Object { $_ -cmatch '^\s*5/5 tests passed\s*$' }).Count -ne 1) { throw 'Missing exact 5/5 packed CPU smoke summary' }
$finalTree=Assert-ReceiptTree
if ($finalTree -cne $guardTree) { throw 'Patched tree changed during build' }
@("post_build_tree=$finalTree",'guard_delta_paths=5','pre_guard_paths=43','pre_guard_path_list_sha256=c0c67020994d2ba3601ae1fbc4a82e4d0295feb3a6964b8cf70f2b98949cab7c') | Add-Content -LiteralPath (Join-Path $out 'provenance.txt')
$deps=@(dumpbin /DEPENDENTS $server)
$deps | Set-Content -LiteralPath (Join-Path $out 'server-dependencies.txt') -Encoding utf8
dumpbin /HEADERS $server | Set-Content -LiteralPath (Join-Path $out 'server-pe-headers.txt') -Encoding utf8
dumpbin /IMPORTS $server | Set-Content -LiteralPath (Join-Path $out 'server-imports.txt') -Encoding utf8
$names=@($deps|ForEach-Object { if ($_ -match '^\s+([A-Za-z0-9._-]+\.dll)\s*$') { $Matches[1].ToLowerInvariant() } }|Sort-Object -Unique)
if ($names -notcontains 'vulkan-1.dll') { throw 'Expected Vulkan loader dependency absent' }
foreach ($name in $names) {
    if ($name -match '^(api-ms-win-|ext-ms-win-)') { continue }
    if ($name -eq 'vulkan-1.dll') { if (-not (Test-Path -LiteralPath $vkLoader -PathType Leaf)) { throw 'Runner source-built loader missing' }; continue }
    if (-not (Test-Path -LiteralPath (Join-Path $env:SystemRoot "System32/$name") -PathType Leaf)) { throw "Unresolved runtime dependency: $name" }
}
$names | Set-Content -LiteralPath (Join-Path $out 'runtime-dll-names.txt') -Encoding utf8
Copy-Item -LiteralPath $server -Destination (Join-Path $out 'llama-server.exe')
Copy-Item -LiteralPath (Join-Path $src 'LICENSE') -Destination (Join-Path $out 'LICENSE-llama.cpp.txt')
Copy-Item -LiteralPath (Join-Path $patchRoot 'LICENSE') -Destination (Join-Path $out 'LICENSE-neutrino2-vulkan.txt')
Copy-Item -LiteralPath (Join-Path $vcpkgRoot 'LICENSE.txt') -Destination (Join-Path $out 'LICENSE-vcpkg.txt')
foreach ($pkg in @('shaderc','glslang','spirv-tools','spirv-headers','vulkan-headers','vulkan-loader')) {
    $license=Join-Path $depsRoot "share/$pkg/copyright"
    if (-not (Test-Path -LiteralPath $license -PathType Leaf)) { throw "Dependency license absent: $pkg" }
    Copy-Item -LiteralPath $license -Destination (Join-Path $out "LICENSE-$pkg.txt")
}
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
@('Unsigned source-built candidate; not an admitted DONNY engine.','Hosted standard CPU runner, no actual Vulkan device, Arc 140V, model, game, vision, voice, or latency result.','No SDK installer, no vendor Ocak binary, no weights or model conversion; first native trial requires independent publisher/closure/owner admission and actual packed GPU op readback.','Vulkan loader and Windows/VC runtime dependencies must be verified on target; not bundled.','Source patch order matches pinned upstream flake; draft patch compiled but draft never used in this recipe/trial.') | Set-Content -LiteralPath (Join-Path $out 'LIMITS.txt') -Encoding utf8
$files=@(Get-ChildItem -LiteralPath $out -Recurse -File|Sort-Object FullName)
$files|ForEach-Object { "$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant())  $([IO.Path]::GetRelativePath($out,$_.FullName).Replace('\','/'))" }|Set-Content -LiteralPath (Join-Path $out 'SHA256SUMS.txt') -Encoding utf8
