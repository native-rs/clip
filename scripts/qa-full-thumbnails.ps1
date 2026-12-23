# Runs inside qa-released-window.ps1 on its synthetic clipboard and private profile.
# Four unique near-corner marks per source let us detect cropping, stretching,
# rotation or clipping; an unrelated text entry distinguishes Restore from no-op.
function Test-FullThumbnails {
    Add-Type -TypeDefinition @'
using System;
public static class ClipEdgeFixture {
    public static bool Intact(int[] pixels,int w,int h,int[] marks,int ow,int oh) {
        var count=new int[4]; var sx=new long[4]; var sy=new long[4];
        int left=w, top=h, right=-1, bottom=-1;
        for(int y=0;y<h;y++) for(int x=0;x<w;x++){
            int rgb=pixels[y*w+x]&0xffffff;
            for(int i=0;i<4;i++){
                int m=marks[i]; // Allow compositor rounding, not a different colour.
                if(Math.Abs((rgb>>16)-(m>>16))>2 || Math.Abs(((rgb>>8)&255)-((m>>8)&255))>2 || Math.Abs((rgb&255)-(m&255))>2)continue;
                count[i]++;sx[i]+=x;sy[i]+=y;
                left=Math.Min(left,x);right=Math.Max(right,x);
                top=Math.Min(top,y);bottom=Math.Max(bottom,y);break;
            }
        }
        for(int i=0;i<4;i++)if(count[i]==0)return false;
        int rw=right-left+1,rh=bottom-top+1;
        for(int i=0;i<4;i++){
            // Centers of 1/5 edge swatches belong near 10/90% of the whole picture.
            double cx=(sx[i]/(double)count[i]-left+.5)/rw,cy=(sy[i]/(double)count[i]-top+.5)/rh;
            if(Math.Abs(cx-((i&1)==0 ? .10:.90))>.07+1.0/rw ||
               Math.Abs(cy-(i<2 ? .10:.90))>.07+1.0/rh)return false;
        }
        return Math.Abs((double)rw*oh-(double)rh*ow)<=2.0*(ow+oh)+.02*rw*oh;
    }
}
'@
    function Test-ActualFrame($spec) {
        $bmp=Frame
        $data=$null
        try {
            $r=[Drawing.Rectangle]::new(0,0,$bmp.Width,$bmp.Height)
            $data=$bmp.LockBits($r,[Drawing.Imaging.ImageLockMode]::ReadOnly,[Drawing.Imaging.PixelFormat]::Format32bppArgb)
            if($data.Stride -ne $bmp.Width*4){throw 'Unexpected screenshot stride'}
            $pixels=[int[]]::new($bmp.Width*$bmp.Height)
            [Runtime.InteropServices.Marshal]::Copy($data.Scan0,$pixels,0,$pixels.Length)
            return [ClipEdgeFixture]::Intact($pixels,$bmp.Width,$bmp.Height,[int[]]$spec.colors,$spec.w,$spec.h)
        } finally {if($data){$bmp.UnlockBits($data)};$bmp.Dispose()}
    }
    function Put-MarkedPng($spec) {
        $im=[Drawing.Bitmap]::new($spec.w,$spec.h)
        $g=[Drawing.Graphics]::FromImage($im)
        $ms=[IO.MemoryStream]::new()
        try {
            $g.Clear([Drawing.Color]::FromArgb(234,230,223))
            $sw=[int]($spec.w/5);$sh=[int]($spec.h/5)
            for($i=0;$i -lt 4;$i++){
                $c=$spec.colors[$i]
                $brush=[Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(($c -shr 16)-band 255,($c -shr 8)-band 255,$c-band 255))
                try {
                    $x=if($i%2){$spec.w-$sw}else{0}
                    $y=if($i-ge 2){$spec.h-$sh}else{0}
                    $g.FillRectangle($brush,$x,$y,$sw,$sh)
                } finally {$brush.Dispose()}
            }
            $im.Save($ms,[Drawing.Imaging.ImageFormat]::Png)
            [ClipReleaseFrame]::Put($fixture.Handle,$pngFmt,$ms.ToArray())
        } finally {$ms.Dispose();$g.Dispose();$im.Dispose()}
    }
    $records=@()
    foreach($shape in @(
        @{name='panorama';w=1600;h=200;colors=@(0x870b61,0x098b7d,0xc92609,0x2657ca)},
        @{name='portrait';w=150;h=1200;colors=@(0x66359d,0xa4124e,0x156c51,0x3875b8)},
        @{name='ordinary';w=420;h=238;colors=@(0x38458a,0x8029a4,0x3c8d0d,0xb22172)}
    )){
        Put-MarkedPng $shape
        $src=[ClipReleaseFrame]::Read($fixture.Handle,$pngFmt)
        $expected=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]$src))
        Start-Sleep -Milliseconds 650
        [ClipReleaseFrame]::Put($fixture.Handle,13,[Text.Encoding]::Unicode.GetBytes("only text: $($shape.name)`0"))
        Start-Sleep -Milliseconds 650
        if($null -ne [ClipReleaseFrame]::Read($fixture.Handle,$pngFmt)){throw 'PNG should be absent before restoring from history'}
        ExecWait $exe ''
        Await {(Panel) -ne [IntPtr]::Zero} 'open resident before aspect/edge check'
        Await {Test-ActualFrame $shape} "$($shape.name) original proportions and all four corners in history"
        SaveFrame "full-$($shape.name)-history"
        Click-InPanel 164 99
        Await {Test-ActualFrame $shape} "$($shape.name) original proportions and all four corners in image grid"
        SaveFrame "full-$($shape.name)-grid"
        # Pick first (newest) image with the mouse. Clipboard is still text.
        Click-InPanel 85 168
        Await {
            # Clipboard ownership changes asynchronously on selection. A short
            # OpenClipboard refusal is not a successful comparison or a mismatch.
            # Await pumps this STA's messages between bounded attempts; never
            # modify the clipboard to make an assertion pass.
            try {$restored=[ClipReleaseFrame]::Read($fixture.Handle,$pngFmt)}
            catch {
                $ex=$_.Exception.GetBaseException()
                if($ex -is [ComponentModel.Win32Exception] -and $ex.NativeErrorCode -in 0,5,1418){return $false}
                throw
            }
            $null -ne $restored -and [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]$restored)) -ceq $expected
        } "$($shape.name) complete original clipboard bytes after selection"
        $records+=@{shape=$shape.name;w=$shape.w;h=$shape.h;originalSha256=$expected;restoredSha256=$expected;allCorners=$true;proportionsPreserved=$true}
        $records | ConvertTo-Json -AsArray -Depth 3 | Set-Content (Join-Path $out 'full-originals.json') -Encoding utf8NoBOM
    }
    return $records
}
