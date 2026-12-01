param(
    [Parameter(Mandatory = $true)][string]$Path,
    [string]$Lang = 'ko-KR',
    [string]$Out = '',
    [string]$DebugInfo = ''
)

# Windows.Media.Ocr wrapper with multi-variant preprocessing tuned for noisy
# Korean captchas (white strip with scribbles over a coloured panel).
#   orig / x2 / x3 gray-stretch / x3 Otsu / x4 median+Otsu / x3 inverted
# The best (longest, most agreed) clean result wins.

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Drawing | Out-Null
Add-Type -AssemblyName System.Runtime.WindowsRuntime | Out-Null
[Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
[Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
[Windows.Storage.StorageFile, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
[Windows.Globalization.Language, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null

Add-Type -TypeDefinition @"
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public static class OcrPrep
{
    public static int[] Pixels(Bitmap b)
    {
        var r = new Rectangle(0, 0, b.Width, b.Height);
        var bd = b.LockBits(r, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        var arr = new int[b.Width * b.Height];
        Marshal.Copy(bd.Scan0, arr, 0, arr.Length);
        b.UnlockBits(bd);
        return arr;
    }

    public static Bitmap FromPixels(int[] arr, int w, int h)
    {
        var b = new Bitmap(w, h, PixelFormat.Format32bppArgb);
        var bd = b.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
        Marshal.Copy(arr, 0, bd.Scan0, arr.Length);
        b.UnlockBits(bd);
        return b;
    }

    public static Bitmap Scale(Bitmap src, double f, InterpolationMode im)
    {
        int w = Math.Max(1, (int)Math.Round(src.Width * f));
        int h = Math.Max(1, (int)Math.Round(src.Height * f));
        var b = new Bitmap(w, h, PixelFormat.Format24bppRgb);
        using (var g = Graphics.FromImage(b))
        {
            g.InterpolationMode = im;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.Clear(Color.White);
            g.DrawImage(src, 0, 0, w, h);
        }
        return b;
    }

    public static Bitmap Pad(Bitmap src, int pad)
    {
        var b = new Bitmap(src.Width + pad * 2, src.Height + pad * 2, PixelFormat.Format24bppRgb);
        using (var g = Graphics.FromImage(b))
        {
            g.Clear(Color.White);
            g.DrawImage(src, pad, pad);
        }
        return b;
    }

    public static int Otsu(Bitmap src)
    {
        int[] p = Pixels(src);
        var hist = new int[256];
        for (int i = 0; i < p.Length; i++)
        {
            int v = p[i];
            int r = (v >> 16) & 255, g = (v >> 8) & 255, b = v & 255;
            hist[(r * 30 + g * 59 + b * 11) / 100]++;
        }
        int total = p.Length;
        double sum = 0;
        for (int i = 0; i < 256; i++) sum += i * hist[i];
        double sumB = 0; int wB = 0; double best = -1; int th = 128;
        for (int t = 0; t < 256; t++)
        {
            wB += hist[t];
            if (wB == 0) continue;
            int wF = total - wB;
            if (wF == 0) break;
            sumB += t * hist[t];
            double mB = sumB / wB, mF = (sum - sumB) / wF;
            double between = wB * (double)wF * (mB - mF) * (mB - mF);
            if (between > best) { best = between; th = t; }
        }
        return th;
    }

    // 3x3 median on grayscale, kills thin scribbles / speckles
    public static Bitmap Median3(Bitmap src)
    {
        int w = src.Width, h = src.Height;
        int[] p = Pixels(src);
        var g = new int[p.Length];
        for (int i = 0; i < p.Length; i++)
        {
            int v = p[i];
            int r = (v >> 16) & 255, gg = (v >> 8) & 255, b = v & 255;
            g[i] = (r * 30 + gg * 59 + b * 11) / 100;
        }
        var o = new int[p.Length];
        var win = new int[9];
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++)
            {
                int n = 0;
                for (int dy = -1; dy <= 1; dy++)
                    for (int dx = -1; dx <= 1; dx++)
                    {
                        int yy = y + dy, xx = x + dx;
                        if (yy < 0) yy = 0; if (yy >= h) yy = h - 1;
                        if (xx < 0) xx = 0; if (xx >= w) xx = w - 1;
                        win[n++] = g[yy * w + xx];
                    }
                Array.Sort(win);
                int m = win[4];
                o[y * w + x] = unchecked((int)0xFF000000) | (m << 16) | (m << 8) | m;
            }
        return FromPixels(o, w, h);
    }

    public static Bitmap GrayStretch(Bitmap src)
    {
        int w = src.Width, h = src.Height;
        int[] p = Pixels(src);
        var g = new int[p.Length];
        int lo = 255, hi = 0;
        for (int i = 0; i < p.Length; i++)
        {
            int v = p[i];
            int r = (v >> 16) & 255, gg = (v >> 8) & 255, b = v & 255;
            int y = (r * 30 + gg * 59 + b * 11) / 100;
            g[i] = y;
            if (y < lo) lo = y;
            if (y > hi) hi = y;
        }
        int span = Math.Max(1, hi - lo);
        var o = new int[p.Length];
        for (int i = 0; i < g.Length; i++)
        {
            int v = (g[i] - lo) * 255 / span;
            if (v < 0) v = 0; if (v > 255) v = 255;
            o[i] = unchecked((int)0xFF000000) | (v << 16) | (v << 8) | v;
        }
        return FromPixels(o, w, h);
    }

    public static Bitmap Binarize(Bitmap src, int threshold, bool invert)
    {
        int w = src.Width, h = src.Height;
        int[] p = Pixels(src);
        var o = new int[p.Length];
        for (int i = 0; i < p.Length; i++)
        {
            int v = p[i];
            int r = (v >> 16) & 255, gg = (v >> 8) & 255, b = v & 255;
            int y = (r * 30 + gg * 59 + b * 11) / 100;
            bool white = y > threshold;
            if (invert) white = !white;
            o[i] = white ? unchecked((int)0xFFFFFFFF) : unchecked((int)0xFF000000);
        }
        return FromPixels(o, w, h);
    }
}
"@ -ReferencedAssemblies 'System.Drawing'

$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    })[0]

function Await($op, [Type]$type) {
    $task = $asTask.MakeGenericMethod($type).Invoke($null, @($op))
    $task.Wait(-1) | Out-Null
    $task.Result
}

$language = [Windows.Globalization.Language]::new($Lang)
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($language)
if ($null -eq $engine) { $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages() }
if ($null -eq $engine) { throw "no OCR engine for $Lang" }

function OcrFile([string]$p) {
    $file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($p)) ([Windows.Storage.StorageFile])
    $stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
    $decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $bitmap = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
    $result = Await ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
    $stream.Dispose()
    return $result.Text
}

function Clean([string]$t) {
    if ($null -eq $t) { return '' }
    $t = $t -replace '[\s\r\n\t]+', ''
    $t = $t -replace '[^0-9A-Za-z\uAC00-\uD7A3]', ''
    return $t
}

$src = [System.Drawing.Bitmap]::FromFile($Path)
$tmpDir = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'ocr_' + [Guid]::NewGuid().ToString('N'))
[System.IO.Directory]::CreateDirectory($tmpDir) | Out-Null

$variants = New-Object System.Collections.ArrayList
function Add-Variant($bmp, [string]$name) {
    $p = [System.IO.Path]::Combine($tmpDir, $name + '.png')
    $bmp.Save($p, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    [void]$script:variants.Add([pscustomobject]@{ name = $name; path = $p })
}

try {
    Add-Variant ([OcrPrep]::Pad($src, 10)) 'orig'

    $x2 = [OcrPrep]::Scale($src, 2, [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor)
    Add-Variant ([OcrPrep]::Pad($x2, 10)) 'x2'

    $x3 = [OcrPrep]::Scale($src, 3, [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic)
    $gray3 = [OcrPrep]::GrayStretch($x3)
    Add-Variant ([OcrPrep]::Pad($gray3, 10)) 'gray3'
    Add-Variant ([OcrPrep]::Pad([OcrPrep]::Binarize($gray3, [OcrPrep]::Otsu($gray3), $false), 10)) 'otsu3'
    Add-Variant ([OcrPrep]::Pad([OcrPrep]::Binarize($gray3, [OcrPrep]::Otsu($gray3), $true), 10)) 'inv3'
    $x3.Dispose(); $gray3.Dispose()

    $x4 = [OcrPrep]::Scale($src, 4, [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor)
    $med = [OcrPrep]::Median3($x4)
    Add-Variant ([OcrPrep]::Pad([OcrPrep]::Binarize($med, [OcrPrep]::Otsu($med), $false), 12)) 'med4'
    $x4.Dispose(); $med.Dispose()

    $votes = @{}
    $order = New-Object System.Collections.ArrayList
    $dump = New-Object System.Collections.ArrayList
    foreach ($v in $variants) {
        try {
            $raw = OcrFile $v.path
            $c = Clean $raw
            [void]$dump.Add($v.name + ' | ' + $raw.Replace("`r", ' ').Replace("`n", ' ') + ' | ' + $c)
            if ($c.Length -eq 0) { continue }
            if ($votes.ContainsKey($c)) { $votes[$c] = $votes[$c] + 1 }
            else { $votes[$c] = 1; [void]$order.Add($c) }
        } catch { [void]$dump.Add($v.name + ' | <error> | ') }
    }

    $maxLen = 0
    foreach ($k in $order) { if ($k.Length -gt $maxLen) { $maxLen = $k.Length } }
    $best = ''
    $bestVotes = 0
    foreach ($k in $order) {
        if ($k.Length -lt $maxLen - 1) { continue }
        $v = $votes[$k]
        if ($v -gt $bestVotes -or ($v -eq $bestVotes -and $k.Length -gt $best.Length)) {
            $bestVotes = $v
            $best = $k
        }
    }

    if ($DebugInfo -ne '') {
        [void]$dump.Add('PICK | ' + $best + ' | votes=' + $bestVotes + ' len=' + $best.Length + '/' + $maxLen)
        [System.IO.File]::WriteAllLines($DebugInfo, $dump, (New-Object System.Text.UTF8Encoding($false)))
    }
} finally {
    try { $src.Dispose() } catch { }
    try { [System.IO.Directory]::Delete($tmpDir, $true) } catch { }
}

if ($Out -ne '') {
    [System.IO.File]::WriteAllText($Out, $best, (New-Object System.Text.UTF8Encoding($false)))
} else {
    Write-Output $best
}
