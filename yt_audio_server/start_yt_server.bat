@echo off
title Prius TRD - YouTube Full Audio Proxy Server
cd /d "%~dp0"
echo Starting YouTube Full-Audio Proxy Server on port 8787...
start "YT Audio Server" /min "C:\Users\Intel\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\python.exe" "%~dp0server.py"
timeout /t 2 /nobreak >nul
echo Starting Cloudflare Tunnel...
"%~dp0cloudflared.exe" tunnel --url http://127.0.0.1:8787
pause
