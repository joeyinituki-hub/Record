Option Explicit

Dim shell, fileSystem, rootPath, panelScript, powershellPath, command, exitCode

Set shell = CreateObject("WScript.Shell")
Set fileSystem = CreateObject("Scripting.FileSystemObject")

rootPath = fileSystem.GetParentFolderName(WScript.ScriptFullName)
panelScript = fileSystem.BuildPath(rootPath, "host\Panel.ps1")
powershellPath = shell.ExpandEnvironmentStrings("%SystemRoot%") & _
    "\System32\WindowsPowerShell\v1.0\powershell.exe"

shell.CurrentDirectory = rootPath
command = QuoteArgument(powershellPath) & _
    " -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File " & _
    QuoteArgument(panelScript)

If WScript.Arguments.Named.Exists("validate") Then
    WScript.Quit 0
End If

' Window style 0 keeps the PowerShell console hidden. Waiting here keeps one
' launcher process alive so the panel exit code can still be reported.
exitCode = shell.Run(command, 0, True)

If exitCode <> 0 Then
    MsgBox "The Kafdino panel could not start. Please run maintenance\Doctor.cmd for details.", _
        vbOKOnly + vbExclamation, "Kafdino"
End If

WScript.Quit exitCode

Function QuoteArgument(ByVal value)
    QuoteArgument = Chr(34) & Replace(value, Chr(34), Chr(34) & Chr(34)) & Chr(34)
End Function
