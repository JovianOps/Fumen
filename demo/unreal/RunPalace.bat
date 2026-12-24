@echo off
rem The same benchmark in the first scene, a stone palace.
set "FUMEN_BENCH_ARGS=%FUMEN_BENCH_ARGS% -palace"
call "%~dp0Run.bat" %*
