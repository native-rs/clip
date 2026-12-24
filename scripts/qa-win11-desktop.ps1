# Passive host diagnostic. Never unlocks a session or interacts with a system overlay.
if ($env:GITHUB_REPOSITORY -cne 'native-rs/clip' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') {throw 'Expected disposable CI desktop'}
if(-not ('ClipInputDesktop' -as [type])){
Add-Type -TypeDefinition @'
using System;using System.Diagnostics;using System.Runtime.InteropServices;using System.Text;
public static class ClipInputDesktop {
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out uint p);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h,StringBuilder name,int n);
    [DllImport("user32.dll",SetLastError=true)] static extern IntPtr OpenInputDesktop(uint f,bool inherit,uint access);
    [DllImport("user32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern bool GetUserObjectInformationW(IntPtr handle,int index,StringBuilder name,int length,out int need);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr h);
    public static string Describe() {
        var h=GetForegroundWindow();uint pid;GetWindowThreadProcessId(h,out pid);var cls=new StringBuilder(128);GetClassName(h,cls,cls.Capacity);
        string proc="none";try{proc=Process.GetProcessById((int)pid).ProcessName;}catch{}
        var desktop=OpenInputDesktop(0,false,1);var name=new StringBuilder(128);int required;
        if(desktop!=IntPtr.Zero){try{GetUserObjectInformationW(desktop,2,name,name.Capacity*2,out required);}finally{CloseDesktop(desktop);}}
        return String.Format("foreground process={0}; class={1}; input desktop={2}; current process session={3}",proc,cls,name,Process.GetCurrentProcess().SessionId);
    }
}
'@
}
$state=[ClipInputDesktop]::Describe()
Write-Host $state
if($state -match '(?i)foreground process=(LockApp|LogonUI|consent|CredentialUIBroker|winlogon);' -or
   $state -notmatch '(?i)input desktop=Default;') {
    throw 'The hosted VM does not expose an unlocked Default input desktop; not attempting to interact'
}
