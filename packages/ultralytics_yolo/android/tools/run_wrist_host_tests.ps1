param(
    [Parameter(Mandatory=$true)][string]$JavaExe,
    [string]$GradleCache = "$env:USERPROFILE/.gradle/caches/modules-2/files-2.1",
    [string]$OutputDirectory = "$PSScriptRoot/../build/wrist-host-tests"
)
$ErrorActionPreference = 'Stop'
$version = '2.2.20'
$deps = @("org.jetbrains.kotlin/kotlin-compiler-embeddable/$version", "org.jetbrains.kotlin/kotlin-stdlib/$version",
    "org.jetbrains.kotlin/kotlin-script-runtime/$version", 'org.jetbrains.kotlin/kotlin-reflect/1.6.10',
    "org.jetbrains.kotlin/kotlin-daemon-embeddable/$version", 'org.jetbrains.kotlinx/kotlinx-coroutines-core-jvm/1.8.0',
    'org.jetbrains/annotations/13.0')
$jars = @($deps | ForEach-Object { Get-ChildItem "$GradleCache/$_" -Recurse -Filter '*.jar' | ForEach-Object FullName })
$stdlib = $jars | Where-Object { $_ -match 'kotlin-stdlib-' }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$root = [IO.Path]::GetFullPath("$PSScriptRoot/..")
$sources = @("$root/src/main/kotlin/com/ultralytics/yolo/WristCropper.kt",
    "$root/src/main/kotlin/com/ultralytics/yolo/WristFrameGate.kt",
    "$root/src/test/kotlin/com/ultralytics/yolo/WristGeometryHostTest.kt")
$jar = Join-Path $OutputDirectory 'wrist-host-tests.jar'
& $JavaExe -cp ($jars -join ';') org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -jvm-target 17 -classpath $stdlib -d $jar @sources
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& $JavaExe -cp "$jar;$stdlib" com.ultralytics.yolo.WristGeometryHostTest
exit $LASTEXITCODE
