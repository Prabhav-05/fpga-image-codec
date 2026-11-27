@echo off
REM run_xsim.bat -- run ONE R4 testbench in Vivado's simulator from a Windows prompt,
REM without creating a project.  (To run everything, use run_vivado.tcl instead.)
REM Open the "Vivado <version> Tcl Shell" (or any cmd window where xvlog is on PATH),
REM go to this sim folder, then:
REM     run_xsim.bat tb_dct2d_stream
REM     run_xsim.bat tb_compressor_top quick             8 image/level runs (full\quick.txt)
REM     run_xsim.bat tb_compressor_top full              all 60 runs        (full\index.txt)
REM     run_xsim.bat tb_compressor_top b2b               two images back to back, no reset
REM     run_xsim.bat tb_compressor_top img_cameraman 1   one image at one level
REM To test the fixed copy:  set RTL=..\rtl_fixed  before running.
REM (cmd splits arguments at "=", so this script takes plain words, not +NAME=value.)
REM The folder path must not contain spaces.
setlocal enabledelayedexpansion
set HERE=%~dp0
set ROOT=%HERE%..
set TB=%ROOT%\tb
if "%VEC%"=="" set VEC=%ROOT%\vectors
if "%RTL%"=="" set RTL=%ROOT%\rtl_fixed
set NAME=%1
set VECF=%VEC:\=/%
set PLUS=-testplusarg VEC=%VECF%
if /i "%2"=="quick" (
    set PLUS=!PLUS! -testplusarg LIST=full/quick.txt
) else if /i "%2"=="full" (
    set PLUS=!PLUS! -testplusarg LIST=full/index.txt
) else if /i "%2"=="b2b" (
    set PLUS=!PLUS! -testplusarg B2B=1
) else if not "%2"=="" (
    set PLUS=!PLUS! -testplusarg IMG=%2
    if not "%3"=="" set PLUS=!PLUS! -testplusarg Q=%3
)
if not exist "%HERE%xsim_build" mkdir "%HERE%xsim_build"
cd /d "%HERE%xsim_build"
set FILES=
for %%f in ("%RTL%\*.sv") do set FILES=!FILES! "%%f"
call xvlog -sv -i "%TB%" "%TB%\%NAME%.sv" !FILES! || goto :eof
call xelab -s %NAME%_snap %NAME% || goto :eof
call xsim %NAME%_snap -R %PLUS% > %NAME%.log
findstr /b /c:"RUN " /c:"TB_RESULT" /c:"  MISMATCH" %NAME%.log
endlocal
