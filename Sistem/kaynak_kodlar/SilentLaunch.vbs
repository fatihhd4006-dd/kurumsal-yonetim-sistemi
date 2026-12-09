If WScript.Arguments.Count < 4 Then WScript.Quit 1

Dim ps1Path, baseDir, browserExe, htmlPath, profileDir, autoSync
ps1Path    = WScript.Arguments(0)
baseDir    = WScript.Arguments(1)
browserExe = WScript.Arguments(2)
htmlPath   = WScript.Arguments(3)
profileDir = WScript.Arguments(4)
autoSync   = ""
If WScript.Arguments.Count >= 6 Then autoSync = WScript.Arguments(5)

Dim q
q = Chr(34)

Dim cmd
cmd = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File " & q & ps1Path & q & _
      " -BaseDir " & q & baseDir & q & _
      " -BrowserExe " & q & browserExe & q & _
      " -HtmlPath " & q & htmlPath & q & _
      " -ProfileDir " & q & profileDir & q
If autoSync = "-AutoSyncOnStart" Then cmd = cmd & " -AutoSyncOnStart"

Dim sh
Set sh = CreateObject("WScript.Shell")
sh.Run cmd, 0, False
