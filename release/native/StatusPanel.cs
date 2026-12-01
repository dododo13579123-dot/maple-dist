using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;
using Timer = System.Windows.Forms.Timer;

// Native window that mirrors release\panel.ps1 exactly.
static class MapleBotPanel
{
    static string dir;
    static Form form;
    static Label lblVer, lblDir, lblGame, lblSup, lblMacro, lblRune, lblLearnC, lblLearnG, lblClock;
    static TextBox logBox;
    static Timer timer;

    static readonly Color Bg = Color.FromArgb(13, 11, 22);
    static readonly Color PanelC = Color.FromArgb(22, 19, 39);
    static readonly Color TextC = Color.FromArgb(234, 230, 247);
    static readonly Color Muted = Color.FromArgb(155, 147, 184);
    static readonly Color Good = Color.FromArgb(74, 222, 128);
    static readonly Color Warn = Color.FromArgb(234, 179, 8);
    static readonly Color Danger = Color.FromArgb(239, 68, 68);
    static readonly Color Line = Color.FromArgb(42, 36, 64);
    static readonly Color Cyan = Color.FromArgb(120, 220, 240);

    static Font F10 = new Font("Malgun Gothic", 10f);
    static Font FTitle = new Font("Malgun Gothic", 14f, FontStyle.Bold);
    static Font FMono = new Font("Consolas", 9f);

    [STAThread]
    static void Main()
    {
        dir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
        if (!File.Exists(Path.Combine(dir, "version.txt")))
        {
            string alt = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MapleBot");
            if (Directory.Exists(alt)) dir = alt;
        }

        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Build();

        timer = new Timer();
        timer.Interval = 2000;
        timer.Tick += (s, e) => RefreshAll();
        timer.Start();

        RefreshAll();
        Application.Run(form);
    }

    static Label Row(Panel parent, string caption, int y)
    {
        var cap = new Label();
        cap.Text = caption;
        cap.ForeColor = Muted;
        cap.Location = new Point(24, y);
        cap.Width = 110;
        parent.Controls.Add(cap);

        var val = new Label();
        val.Text = "-";
        val.ForeColor = TextC;
        val.Font = F10;
        val.Location = new Point(140, y - 2);
        val.AutoSize = true;
        parent.Controls.Add(val);
        return val;
    }

    static void Build()
    {
        form = new Form();
        form.Text = "메이플스토리 매크로 - 상태";
        form.ClientSize = new Size(600, 560);
        form.MinimumSize = new Size(520, 440);
        form.StartPosition = FormStartPosition.CenterScreen;
        form.BackColor = Bg;
        form.ForeColor = TextC;
        form.Font = F10;

        var head = new Panel();
        head.Dock = DockStyle.Top;
        head.Height = 54;
        head.BackColor = PanelC;
        form.Controls.Add(head);

        var title = new Label();
        title.Text = "메이플스토리 매크로   상태";
        title.Font = FTitle;
        title.ForeColor = Cyan;
        title.Location = new Point(20, 12);
        title.AutoSize = true;
        head.Controls.Add(title);

        var body = new Panel();
        body.Dock = DockStyle.Fill;
        body.BackColor = Bg;
        form.Controls.Add(body);

        lblVer = Row(body, "버전", 18);
        lblDir = Row(body, "설치 경로", 44);

        lblGame = Row(body, "게임(msw)", 80);
        lblSup = Row(body, "슈퍼바이저", 106);
        lblMacro = Row(body, "매크로", 132);
        lblRune = Row(body, "룬 도구", 158);

        lblLearnC = Row(body, "캡차 학습", 194);
        lblLearnG = Row(body, "노드 학습", 220);

        var logCap = new Label();
        logCap.Text = "최근 패치 로그";
        logCap.ForeColor = Muted;
        logCap.Location = new Point(24, 258);
        logCap.AutoSize = true;
        body.Controls.Add(logCap);

        logBox = new TextBox();
        logBox.Multiline = true;
        logBox.ReadOnly = true;
        logBox.ScrollBars = ScrollBars.Vertical;
        logBox.BackColor = PanelC;
        logBox.ForeColor = Muted;
        logBox.BorderStyle = BorderStyle.FixedSingle;
        logBox.Font = FMono;
        logBox.Location = new Point(24, 284);
        logBox.Size = new Size(552, 210);
        logBox.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right | AnchorStyles.Bottom;
        body.Controls.Add(logBox);

        lblClock = new Label();
        lblClock.Text = "";
        lblClock.ForeColor = Muted;
        lblClock.Location = new Point(24, 508);
        lblClock.AutoSize = true;
        lblClock.Anchor = AnchorStyles.Bottom | AnchorStyles.Left;
        body.Controls.Add(lblClock);

        // head must dock first so the body fills the remaining space
        form.Controls.SetChildIndex(head, form.Controls.Count - 1);
    }

    static bool Running(string name)
    {
        try { return Process.GetProcessesByName(name).Length > 0; } catch { return false; }
    }

    static bool ScriptOn(string leaf)
    {
        try
        {
            foreach (var p in Process.GetProcessesByName("powershell"))
            {
                using (var s = new System.Management.ManagementObjectSearcher("SELECT CommandLine FROM Win32_Process WHERE ProcessId=" + p.Id))
                {
                    foreach (var o in s.Get())
                    {
                        object v = o["CommandLine"];
                        if (v != null && v.ToString().IndexOf(leaf, StringComparison.OrdinalIgnoreCase) >= 0) return true;
                    }
                }
            }
        }
        catch { }
        return false;
    }

    static int CountBins(string sub, string pattern)
    {
        try
        {
            string d = Path.Combine(dir, sub);
            return Directory.Exists(d) ? Directory.GetFiles(d, pattern).Length : 0;
        }
        catch { return 0; }
    }

    static void RefreshAll()
    {
        string ver = "-";
        try
        {
            string vt = Path.Combine(dir, "version.txt");
            if (File.Exists(vt)) ver = File.ReadAllText(vt).Trim();
            else
            {
                string mf = Path.Combine(dir, "manifest.json");
                if (File.Exists(mf))
                {
                    var m = Regex.Match(File.ReadAllText(mf), "\"version\"\\s*:\\s*\"([^\"]+)\"");
                    if (m.Success) ver = m.Groups[1].Value;
                }
            }
        }
        catch { }
        lblVer.Text = ver;
        lblDir.Text = dir;

        bool g = Running("msw"), sup = ScriptOn("supervisor.ps1"), mac = Running("maplebot"), rune = Running("rune_tool");

        lblGame.Text = g ? "실행 중" : "대기";
        lblGame.ForeColor = g ? Good : Warn;

        lblSup.Text = sup ? "실행 중" : "정지";
        lblSup.ForeColor = sup ? Good : Danger;

        lblMacro.Text = mac ? "실행 중" : "정지";
        lblMacro.ForeColor = mac ? Good : Warn;

        lblRune.Text = rune ? "실행 중" : "대기";
        lblRune.ForeColor = rune ? Good : Muted;

        int c = CountBins("captcha_templates", "auto_*.bin");
        int gg = CountBins("gather_templates", "auto_*.bin");
        lblLearnC.Text = c + " 개";
        lblLearnC.ForeColor = c > 0 ? Good : Muted;
        lblLearnG.Text = gg + " 개";
        lblLearnG.ForeColor = gg > 0 ? Good : Muted;

        var sb = new StringBuilder();
        try
        {
            string lp = Path.Combine(dir, "autopatch.log");
            if (File.Exists(lp))
            {
                var lines = File.ReadAllLines(lp);
                int from = Math.Max(0, lines.Length - 8);
                for (int i = from; i < lines.Length; i++) sb.AppendLine(lines[i]);
            }
        }
        catch { }
        if (sb.Length == 0) sb.Append("(로그 없음)");
        logBox.Text = sb.ToString();

        lblClock.Text = DateTime.Now.ToString("HH:mm:ss") + "  갱신 (2초)";
    }
}
