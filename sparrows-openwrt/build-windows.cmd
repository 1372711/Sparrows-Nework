@echo off
rem Sparrows builder for Windows: double-click this file.
rem It starts the builder page in a container, then opens the page in your browser: the same page as
rem ./build.sh on Linux, with the same images. Needs Docker Desktop or Podman Desktop, installed once
rem (the Sparrows Tao, "Build on Windows or a Mac"). OpenWrt's Image Builder runs on 64-bit Linux only:
rem the container brings that Linux along (builder\Containerfile).
rem Keep this window open while you use the page. "Close the builder" in the page, or Ctrl+C here,
rem stops it.
rem Shared with the container: this sparrows folder (keys, secrets and images stay in it) and copies of
rem your SSH PUBLIC keys. Never a private key. The page is reachable from this PC only (127.0.0.1).
rem Messages have no accents: the Windows console may not show them.
rem Status: NOT YET TESTED on Windows (2026-12-06). The same steps as build-mac.command, run on Linux.
rem This file keeps Windows line ends (CRLF): see .gitattributes.

setlocal EnableExtensions
title Sparrows builder
cd /d "%~dp0"
set "HERE=%~dp0"
if "%HERE:~-1%"=="\" set "HERE=%HERE:~0,-1%"
for %%p in ("%HERE%\..") do set "KIT=%%~fp"
set "IMG=sparrows-builder"
set "PORT=8471"
set "PUB="

rem ---- 1. A container engine that answers: Docker, else Podman ----
set "ENGINE="
set "FOUND="
for %%e in (docker podman) do (
  if not defined ENGINE (
    where %%e >nul 2>nul && (
      set "FOUND=%%e"
      %%e info >nul 2>nul && set "ENGINE=%%e"
    )
  )
)
if not defined FOUND (
  echo.
  echo  EN  Install Docker Desktop or Podman Desktop first ^(the Sparrows Tao says how^), then double-click this file again.
  echo  FR  Installez d'abord Docker Desktop ou Podman Desktop ^(le Tao de Sparrows explique comment^), puis double-cliquez a nouveau sur ce fichier.
  echo  ES  Instale primero Docker Desktop o Podman Desktop ^(el Tao de Sparrows explica como^) y vuelva a hacer doble clic en este archivo.
  goto :fail
)
if not defined ENGINE (
  echo.
  echo  EN  %FOUND% is installed but not running. Open Docker Desktop ^(or Podman Desktop^), wait until it says it is running, then double-click this file again.
  echo  FR  %FOUND% est installe mais ne tourne pas. Ouvrez Docker Desktop ^(ou Podman Desktop^), attendez qu'il soit pret, puis double-cliquez a nouveau sur ce fichier.
  echo  ES  %FOUND% esta instalado pero no funciona. Abra Docker Desktop ^(o Podman Desktop^), espere a que este listo y vuelva a hacer doble clic en este archivo.
  goto :fail
)
set "RUNNING="
for /f %%i in ('%ENGINE% ps -q --filter name^=sparrows-builder') do set "RUNNING=%%i"
if defined RUNNING (
  echo.
  echo  EN  The builder is already open, in another window. Use that one, or close it there first.
  echo  FR  L'atelier est deja ouvert, dans une autre fenetre. Utilisez celle-la, ou fermez-le d'abord.
  echo  ES  El taller ya esta abierto, en otra ventana. Use esa, o cierrelo antes.
  goto :fail
)

rem ---- 2. Your SSH key: the stations let in only the computers whose public key is in their image ----
if exist "%USERPROFILE%\.ssh\*.pub" goto :haskey
where ssh-keygen >nul 2>nul || goto :haskey
echo.
echo  EN  You have no SSH key yet. The stations have no password: they let in only the computers whose key is in their image.
echo  FR  Vous n'avez pas encore de cle SSH. Les stations n'ont pas de mot de passe : elles ne laissent entrer que les ordinateurs dont la cle est dans leur image.
echo  ES  Aun no tiene clave SSH. Las estaciones no tienen contrasena: solo dejan entrar a los ordenadores cuya clave esta en su imagen.
choice /c YN /m "Make one now / En creer une maintenant / Crear una ahora"
if errorlevel 2 goto :haskey
echo  EN  Choose a passphrase, twice: it protects the key if this PC is stolen. Keep a copy of %USERPROFILE%\.ssh\id_ed25519 on a USB stick.
echo  FR  Choisissez une phrase de passe, deux fois : elle protege la cle si ce PC est vole. Gardez une copie de %USERPROFILE%\.ssh\id_ed25519 sur une cle USB.
echo  ES  Elija una frase de paso, dos veces: protege la clave si le roban este PC. Guarde una copia de %USERPROFILE%\.ssh\id_ed25519 en una memoria USB.
if not exist "%USERPROFILE%\.ssh" mkdir "%USERPROFILE%\.ssh"
ssh-keygen -t ed25519 -C sparrows-admin -f "%USERPROFILE%\.ssh\id_ed25519"
:haskey
rem Public halves only, in a folder of their own
set "PUB=%TEMP%\sparrows-pub-%RANDOM%%RANDOM%"
mkdir "%PUB%" >nul 2>nul
copy /y "%USERPROFILE%\.ssh\*.pub" "%PUB%\" >nul 2>nul

rem ---- 3. The page's key: only the browser tab opened with it can use the page ----
set "KEY="
for /f "usebackq delims=" %%k in (`powershell -NoProfile -Command "$b = New-Object byte[] 24; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b); -join ($b | ForEach-Object { $_.ToString('x2') })"`) do set "KEY=%%k"
if not defined KEY (
  echo  EN  Could not make a key. / FR  Impossible de creer une cle. / ES  No se pudo crear una clave.
  goto :fail
)

rem ---- 4. The container: built here from builder\Containerfile (quick after the first time) ----
echo.
echo  EN  Preparing the builder. The first time takes a few minutes: it downloads a small Linux.
echo  FR  Preparation de l'atelier. La premiere fois prend quelques minutes : il telecharge un petit Linux.
echo  ES  Preparando el taller. La primera vez tarda unos minutos: descarga un pequeno Linux.
echo.
%ENGINE% build --platform linux/amd64 -t %IMG% -f builder\Containerfile builder
if errorlevel 1 (
  echo.
  echo  EN  The builder could not be prepared ^(see the lines above^). Is this PC on the Internet?
  echo  FR  L'atelier n'a pas pu etre prepare ^(voir les lignes au-dessus^). Ce PC est-il sur Internet ?
  echo  ES  No se pudo preparar el taller ^(vea las lineas de arriba^). Esta este PC conectado a Internet?
  goto :fail
)

rem ---- 5. The browser opens the page once it answers (curl.exe comes with Windows 10 and 11) ----
start "" /b powershell -NoProfile -Command "for ($i = 0; $i -lt 300; $i++) { & curl.exe -s -o NUL --noproxy '*' 'http://127.0.0.1:%PORT%/'; if ($LASTEXITCODE -eq 0) { Start-Process 'http://127.0.0.1:%PORT%/#%KEY%'; break }; Start-Sleep -Seconds 1 }"

rem ---- 6. Run it. Podman maps your user into the container (keep-id) so it can write your folder ----
rem SPARROWS_LATEST=copy: build\images\latest is a copy, as Windows can't follow the container's links
set "USERNS="
if /i "%ENGINE%"=="podman" set "USERNS=--userns=keep-id"
%ENGINE% run --rm -it --name sparrows-builder --platform linux/amd64 %USERNS% -p 127.0.0.1:%PORT%:8471 -v "%KIT%:/sparrows" -v "%PUB%:/pubkeys:ro" -v sparrows-work:/work -e SPARROWS_PAGE_KEY=%KEY% -e "SPARROWS_HOST_DIR=%HERE%" -e SPARROWS_SSH_DIR=/pubkeys -e SPARROWS_LATEST=copy %IMG%

if defined PUB rmdir /s /q "%PUB%" >nul 2>nul
echo.
echo  EN  The builder is closed. You can close this window.
echo  FR  L'atelier est ferme. Vous pouvez fermer cette fenetre.
echo  ES  El taller esta cerrado. Puede cerrar esta ventana.
pause
exit /b 0

:fail
if defined PUB rmdir /s /q "%PUB%" >nul 2>nul
echo.
pause
exit /b 1
