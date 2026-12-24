@echo off
rem Builds the benchmark if needed, then runs it. Optional: Run.bat "D:\path\to\UE_5.9"
setlocal
set "UE=%~1"
if not defined UE for /f "tokens=2,*" %%a in ('reg query "HKLM\SOFTWARE\EpicGames\Unreal Engine\5.9" /v InstalledDirectory 2^>nul ^| findstr "InstalledDirectory"') do set "UE=%%b"
if not defined UE for /f "tokens=2,*" %%a in ('reg query "HKCU\SOFTWARE\Epic Games\Unreal Engine\Builds" /v 5.9 2^>nul ^| findstr "REG_SZ"') do set "UE=%%b"
if not exist "%UE%\Engine\Build\BatchFiles\Build.bat" (
  echo Unreal Engine 5.9 was not found. Start this again with its folder: Run.bat "D:\path\to\UE_5.9"
  pause
  exit /b 1
)
echo Preparing the benchmark. The first time takes a few minutes.
call "%UE%\Engine\Build\BatchFiles\Build.bat" UnrealEditor Win64 Development -Project="%~dp0FumenVsLumen.uproject" -WaitMutex
if errorlevel 1 (
  echo The build failed. Unreal needs Visual Studio with the C++ game tools.
  pause
  exit /b 1
)
start "" "%UE%\Engine\Binaries\Win64\UnrealEditor.exe" "%~dp0FumenVsLumen.uproject" -game -windowed -ResX=1920 -ResY=1080 -nosound -nosplash %FUMEN_BENCH_ARGS%
