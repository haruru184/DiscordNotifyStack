@echo off
set "S=%~dp0DiscordNotifyStack.ps1"
if not exist "%S%" (
  echo DiscordNotifyStack.ps1 が見つかりません。
  echo zipの中から直接開かず、すべて展開してから実行してください。
  pause
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%S%" -Check
if errorlevel 1 (
  echo.
  echo 起動できませんでした。上のメッセージを確認してください。
  echo 「デジタル署名されていません」と出る場合は、DiscordNotifyStack.ps1 を右クリックし、
  echo プロパティの「許可する」にチェックしてから、もう一度実行してください。
  pause
  exit /b 1
)
start "" powershell.exe -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "%S%"
