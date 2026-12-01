@echo off
rem Rebuild FortenbachLab.MultiClampCommander.dll from MultiClampCommanderReader.cs
rem (64-bit, .NET Framework 4 compiler that ships with Windows). Close MATLAB first:
rem MATLAB keeps a loaded .NET assembly locked until it exits.
cd /d "%~dp0"
"%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:library /platform:x64 /optimize /out:FortenbachLab.MultiClampCommander.dll MultiClampCommanderReader.cs
