param(
    [Parameter(Mandatory = $true)][string]$Path,
    [string]$Lang = 'ko-KR',
    [string]$Out = '',
    [int]$Scale = 3
)

# Windows.Media.Ocr wrapper with multi-variant preprocessing.
# Variants: upscaled color, grayscale + contrast stretch, binarized,
#           inverted binarized (light text on dark), 2x nearest upscale.
# The best (longest, cleanest) result wins.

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

    // grayscale + linear contrast stretch (0..255), returns 32bpp bitmap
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
    [void]$script:variants.Add($p)
}

try {
    Add-Variant ([OcrPrep]::Pad($src, 10)) 'orig'

    $big2 = [OcrPrep]::Scale($src, 2, [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor)
    Add-Variant ([OcrPrep]::Pad($big2, 10)) 'x2'

    $big = [OcrPrep]::Scale($src, 3, [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic)
    $gray = [OcrPrep]::GrayStretch($big)
    Add-Variant ([OcrPrep]::Pad($gray, 10)) 'gray'
    Add-Variant ([OcrPrep]::Pad([OcrPrep]::Binarize($gray, 140, $false), 10)) 'bin'
    Add-Variant ([OcrPrep]::Pad([OcrPrep]::Binarize($gray, 140, $true), 10)) 'inv'
    $big.Dispose(); $gray.Dispose()

    $big4 = [OcrPrep]::Scale($src, 4, [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor)
    Add-Variant ([OcrPrep]::Pad($big4, 12)) 'x4'

    # vote: same text from several variants is a strong signal
    $votes = @{}
    $order = New-Object System.Collections.ArrayList
    foreach ($p in $variants) {
        try {
            $c = Clean (OcrFile $p)
            if ($c.Length -eq 0) { continue }
            if ($votes.ContainsKey($c)) { $votes[$c] = $votes[$c] + 1 }
            else { $votes[$c] = 1; [void]$order.Add($c) }
        } catch { }
    }

    # prefer the longest reads, but let agreement between variants decide near-ties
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
} finally {
    try { $src.Dispose() } catch { }
    try { [System.IO.Directory]::Delete($tmpDir, $true) } catch { }
}

if ($Out -ne '') {
    [System.IO.File]::WriteAllText($Out, $best, (New-Object System.Text.UTF8Encoding($false)))
} else {
    Write-Output $best
}

# build 1.2.12 (multi-variant OCR, voting)
