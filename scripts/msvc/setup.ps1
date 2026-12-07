# Dot-source from an x64 Visual Studio developer environment.
$ErrorActionPreference = "Stop"
$sessionTemp = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [System.IO.Path]::GetTempPath() }
$tools = Join-Path $sessionTemp "wasmoon-msvc-$PID"
New-Item -ItemType Directory -Force $tools | Out-Null
if (-not $env:RUNNER_TEMP) {
    Register-EngineEvent -SourceIdentifier PowerShell.Exiting -MessageData $tools -Action {
        Remove-Item -LiteralPath $event.MessageData -Recurse -Force
    } | Out-Null
}
$env:WASMOON_MSVC_CL = (Get-Command cl.exe -ErrorAction Stop).Source
$env:WASMOON_MSVC_LIB = (Get-Command lib.exe -ErrorAction Stop).Source
$env:WASMOON_MSVC_ML64 = (Get-Command ml64.exe -ErrorAction Stop).Source
& $env:WASMOON_MSVC_CL /nologo /std:c11 /MT /D_CRT_SECURE_NO_WARNINGS "$PSScriptRoot/driver.c" "/Fe$tools/wasmoon-cl.exe" "/Fo$tools/driver.obj"
if ($LASTEXITCODE -ne 0) { throw "MSVC driver build failed" }
Remove-Item -LiteralPath "$tools/driver.obj"
Copy-Item "$tools/wasmoon-cl.exe" "$tools/lib.exe" -Force
$env:MOON_CC = Join-Path $tools "wasmoon-cl.exe"
Write-Host "C compiler: $env:WASMOON_MSVC_CL"
Write-Host "Assembler: $env:WASMOON_MSVC_ML64"
if ($env:GITHUB_ENV) {
    foreach ($name in @("WASMOON_MSVC_CL", "WASMOON_MSVC_LIB", "WASMOON_MSVC_ML64", "MOON_CC")) {
        "$name=$([Environment]::GetEnvironmentVariable($name))" >> $env:GITHUB_ENV
    }
}
